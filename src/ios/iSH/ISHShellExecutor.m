#import "ISHShellExecutor.h"
#import "ISHKernel.h"

#include <poll.h>
#include <stdatomic.h>
#include "ish/kernel/init.h"
#include "ish/kernel/calls.h"
#include "ish/kernel/task.h"
#include "ish/kernel/signal.h"
#include "ish/kernel/fs.h"
#include "ish/fs/devices.h"
#include "ish/fs/real.h"
#include "ISHShellLaunch.h"

#pragma mark - Leak Guard Tunables

/// Hard cap on how long a single reader thread may live.
///
/// Not a command timeout — callers set their own, and this is far above any of
/// them. It only bounds the damage from a reader that never observed the
/// signal to stop, so a stranded thread cannot hold a concurrent-queue slot
/// for the life of the process.
static const NSTimeInterval ISHShellExecutorReaderMaxLifetime = 3600.0; // 1h

/// How often the stale-context sweeper runs.
static const NSTimeInterval ISHShellExecutorSweepInterval = 60.0;

/// How long past its last sign of life a context may sit in _activeExecutions
/// before the sweeper reclaims it. Must comfortably exceed the longest command
/// anyone runs, because the sweeper cannot distinguish "still working" from
/// "stranded" — it only sees an entry that has been there a long time.
static const NSTimeInterval ISHShellExecutorStaleContextAge = 7200.0; // 2h

#pragma mark - Result Implementation

@interface ISHShellExecutionResult ()
@property (nonatomic, readwrite) int exitCode;
@property (nonatomic, readwrite) int pid;
@property (nonatomic, readwrite) ISHShellExecutorError error;
@property (nonatomic, readwrite, copy) NSString *output;
@property (nonatomic, readwrite, copy) NSString *errorOutput;
@property (nonatomic, readwrite) NSTimeInterval duration;
@end

@implementation ISHShellExecutionResult
@end

#pragma mark - Execution Context

@interface ISHShellProcess ()
@property (nonatomic) pid_t_ pid;
@property (nonatomic) pid_t_ pgid;
@property (nonatomic) struct task *leader;
@end

@implementation ISHShellProcess
- (void)dealloc {
    if (_pid > 1) ISHUnpinInitChild(_pid);
}
@end

@interface ISHShellExecutionContext : NSObject {
    int _stdoutPipe[2];
    int _stderrPipe[2];
    /// Reader count. A C11 atomic integer rather than an `atomic`
    /// property: `self.liveReaders--` on an atomic property is still a
    /// read-modify-write with a gap between the load and the store, so two
    /// readers finishing at once can both read N and both store N-1. Losing a
    /// decrement leaves the count permanently above zero and the pipes never
    /// close; losing it the other way closes them while a reader still polls.
    _Atomic int32_t _liveReaders;
}
@property (nonatomic) int guestPid;
@property (nonatomic) ISHShellProcess *process;
@property (nonatomic) dispatch_semaphore_t callbackSlots;
@property (nonatomic) NSDate *startTime;
@property (nonatomic, copy) ISHShellLineCallback lineCallback;
@property (nonatomic, copy) ISHShellCompletionCallback completion;
@property (nonatomic) NSMutableString *stdoutBuffer;
@property (nonatomic) NSMutableString *stderrBuffer;
@property (nonatomic) dispatch_semaphore_t waitSemaphore;
@property (nonatomic) ISHShellExecutionResult *result;
@property (atomic) BOOL isCompleted;
/// Readers still running for this context. Incremented before each reader is
/// dispatched and decremented as it returns, so `cleanup` can tell whether the
/// pipe fds are still being polled. Reserve both before publishing the pid.
@property (readonly) int32_t liveReaders;
- (void)reservePipeReaders;
/// Returns the count remaining after this reader leaves.
- (int32_t)releaseReader;
/// Set once the run has been finalised (by exit OR by timeout), so the two
/// paths cannot both finalise the same context. See +finalizeContext:.
@property (atomic) BOOL didFinalize;
/// Set by +processDidExit: so the last pipe reader reaching EOF can trigger
/// immediate finalization (0ms wait) instead of idling for the 200ms fallback.
@property (atomic) BOOL processExited;
@property (atomic) int pendingExitCode;

- (int *)stdoutPipe;
- (int *)stderrPipe;
- (BOOL)closePipesIfNoReaders;

@end

@implementation ISHShellExecutionContext

- (int *)stdoutPipe {
    return _stdoutPipe;
}

- (int *)stderrPipe {
    return _stderrPipe;
}

- (instancetype)init {
    if (self = [super init]) {
        atomic_init(&_liveReaders, 0);
        _callbackSlots = dispatch_semaphore_create(2);
        _stdoutBuffer = [NSMutableString string];
        _stderrBuffer = [NSMutableString string];
        _stdoutPipe[0] = -1;
        _stdoutPipe[1] = -1;
        _stderrPipe[0] = -1;
        _stderrPipe[1] = -1;
        _result = [[ISHShellExecutionResult alloc] init];
        _result.error = ISHShellExecutorErrorNone;
    }
    return self;
}

/// Close the pipe fds, but ONLY once no reader thread is still polling them.
/// Returns YES if the fds were closed (or were already closed).
///
/// Closing an fd that another thread is blocked in poll() on is a
/// use-after-free of the descriptor number: poll does not fail, the number is
/// immediately reusable, and the next pipe()/open() in the process hands the
/// same number to someone else — after which this reader is reading a
/// DIFFERENT command's pipe and appending that output to this command's
/// buffer. So the close is gated on the reader count reaching zero; readers
/// are told to stop by `isCompleted`, and whoever observes the last one leave
/// performs the close.
///
/// The fd array is guarded by @synchronized(self) because the closing thread
/// and the last reader can reach here at the same time; without it both can
/// see a non-negative fd and close it twice, and a double close is just as
/// dangerous as an early one (it can close an unrelated, freshly-recycled fd).
- (int32_t)liveReaders {
    return atomic_load_explicit(&_liveReaders, memory_order_acquire);
}

- (void)reservePipeReaders {
    atomic_store_explicit(&_liveReaders, 2, memory_order_release);
}

- (int32_t)releaseReader {
    return atomic_fetch_sub_explicit(&_liveReaders, 1, memory_order_acq_rel) - 1;
}

- (BOOL)closePipesIfNoReaders {
    if (self.liveReaders > 0) return NO;
    @synchronized(self) {
        if (_stdoutPipe[0] >= 0) close(_stdoutPipe[0]);
        if (_stdoutPipe[1] >= 0) close(_stdoutPipe[1]);
        if (_stderrPipe[0] >= 0) close(_stderrPipe[0]);
        if (_stderrPipe[1] >= 0) close(_stderrPipe[1]);
        _stdoutPipe[0] = _stdoutPipe[1] = -1;
        _stderrPipe[0] = _stderrPipe[1] = -1;
    }
    return YES;
}

/// Ask readers to stop, then close if they already have.
///
/// Kept as `cleanup` because existing call sites use it, but note the two
/// distinct cases: on the failure paths in the launch routine no reader has
/// been started yet (liveReaders == 0), so this closes immediately, which is
/// what those paths need. Once readers are running the close is deferred to
/// whichever reader exits last.
- (void)cleanup {
    self.isCompleted = YES;
    [self closePipesIfNoReaders];
}

- (void)dealloc {
    // Last resort. If a reader were somehow still running, `self` could not be
    // deallocating — the reader block retains the context — so by definition
    // liveReaders is 0 here and closing is safe.
    [self closePipesIfNoReaders];
}

@end

#pragma mark - Executor Implementation

@implementation ISHShellExecutor

static NSMutableDictionary<NSNumber *, ISHShellExecutionContext *> *_activeExecutions;
static dispatch_queue_t _readerQueue;
static dispatch_once_t _onceToken;
static dispatch_source_t _sweepTimer;

/// Live reader threads across all executions. The leak this file exists to
/// prevent shows up here as a number that only ever goes up: each stranded
/// command pins two readers on a DISPATCH_QUEUE_CONCURRENT queue, and once
/// GCD's worker pool is exhausted no new command can run at all.
static _Atomic int32_t _globalLiveReaders = 0;
/// How many contexts the sweeper has had to reclaim. Non-zero means a run
/// finished without either the exit notification or the timeout path
/// finalising it — i.e. a bug upstream of the sweeper, worth seeing in logs.
static _Atomic int32_t _sweptContexts = 0;

+ (void)initialize {
    if (self == [ISHShellExecutor class]) {
        _activeExecutions = [NSMutableDictionary dictionary];
        dispatch_once(&_onceToken, ^{
            _readerQueue = dispatch_queue_create("com.ish.shellexecutor.reader",
                                                 DISPATCH_QUEUE_CONCURRENT);
        });

        // Register for process exit notifications
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(processDidExit:)
                                                     name:ISHProcessExitedNotification
                                                   object:nil];

        [self startStaleContextSweeper];
    }
}

#pragma mark - Stale Context Sweeper

/// Periodically reclaim contexts that were never finalised.
///
/// The timeout path and the exit notification between them should finalise
/// every run, so in a correct build this never fires. It is here because the
/// failure it guards against is not proportionate: one missed teardown pins
/// two reader threads for the life of the process, and enough of them make the
/// app unable to run any command until the device is restarted. A periodic
/// check is cheap; that outcome is not.
///
/// Anything it reclaims is a bug upstream, so it logs at a level meant to be
/// noticed rather than cleaning up quietly.
+ (void)startStaleContextSweeper {
    _sweepTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                         dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_timer(_sweepTimer,
                              dispatch_time(DISPATCH_TIME_NOW,
                                            (int64_t)(ISHShellExecutorSweepInterval * NSEC_PER_SEC)),
                              (uint64_t)(ISHShellExecutorSweepInterval * NSEC_PER_SEC),
                              (uint64_t)(5 * NSEC_PER_SEC));   // generous leeway: not time-critical
    dispatch_source_set_event_handler(_sweepTimer, ^{
        [self sweepStaleContexts];
    });
    dispatch_resume(_sweepTimer);
}

+ (void)sweepStaleContexts {
    NSMutableArray<ISHShellExecutionContext *> *stale = [NSMutableArray array];

    // Collect under the lock, finalise outside it. finalizeContext: invokes
    // the caller's completion block, and running arbitrary caller code while
    // holding the registry lock is how a deadlock gets introduced — that block
    // is free to start another command.
    @synchronized(_activeExecutions) {
        for (NSNumber *key in _activeExecutions) {
            ISHShellExecutionContext *ctx = _activeExecutions[key];
            NSTimeInterval age = -[ctx.startTime timeIntervalSinceNow];
            if (age > ISHShellExecutorStaleContextAge) {
                [stale addObject:ctx];
            }
        }
    }

    if (stale.count == 0) return;

    NSLog(@"ISHShellExecutor[sweep]: reclaiming %lu stale context(s) — these should "
          @"have been finalised by exit or timeout; liveReaders=%d",
          (unsigned long)stale.count, atomic_load_explicit(&_globalLiveReaders, memory_order_relaxed));

    for (ISHShellExecutionContext *ctx in stale) {
        NSLog(@"ISHShellExecutor[sweep]: pid=%d age=%.0fs isCompleted=%d readers=%d",
              ctx.guestPid, -[ctx.startTime timeIntervalSinceNow],
              ctx.isCompleted, ctx.liveReaders);
        atomic_fetch_add_explicit(&_sweptContexts, 1, memory_order_relaxed);
        [self finalizeContext:ctx exitCode:-1 error:ISHShellExecutorErrorTimeout];
    }
}

/// Reader/leak counters, for diagnosing this class of problem from a log.
+ (NSString *)leakGuardStatus {
    NSUInteger active;
    @synchronized(_activeExecutions) { active = _activeExecutions.count; }
    return [NSString stringWithFormat:
            @"activeExecutions=%lu liveReaders=%d sweptContexts=%d",
            (unsigned long)active, atomic_load_explicit(&_globalLiveReaders, memory_order_relaxed),
            atomic_load_explicit(&_sweptContexts, memory_order_relaxed)];
}

#pragma mark - Public API

+ (int)executeCommand:(NSString *)command
         lineCallback:(ISHShellLineCallback)lineCallback
           completion:(ISHShellCompletionCallback)completion {
    return [self executeCommand:command process:[ISHShellProcess new] lineCallback:lineCallback completion:completion];
}

+ (int)executeCommand:(NSString *)command process:(ISHShellProcess *)process
         lineCallback:(ISHShellLineCallback)lineCallback completion:(ISHShellCompletionCallback)completion {
    // [T-heredoc-trailing-newline] busybox ash's heredoc parser needs a newline
    // after the terminator line to confirm the here-doc is closed. When the
    // command string ends exactly at the terminator with no trailing "\n"
    // (e.g. `python3 <<'EOF'\n…\nEOF`), ash keeps waiting for the terminator,
    // hits end-of-input, and fails with `unexpected end of file (expecting ")")`
    // — a 100% deterministic failure for any heredoc-terminated command.
    // Appending a newline is harmless for every other command (a trailing blank
    // line is a no-op in sh) and fixes the heredoc case. Applies to ALL
    // shell_execute commands since they all funnel through here.
    NSString *normalized = [command hasSuffix:@"\n"] ? command : [command stringByAppendingString:@"\n"];
    return [self executeExecutable:@"/bin/sh"
                         arguments:@[@"-c", normalized]
                       environment:nil stdinData:nil fsContext:0 process:process
                      lineCallback:lineCallback
                        completion:completion];
}

+ (int)executeExecutable:(NSString *)executable
               arguments:(NSArray<NSString *> *)arguments
             environment:(NSDictionary<NSString *, NSString *> *)environment
            lineCallback:(ISHShellLineCallback)lineCallback
              completion:(ISHShellCompletionCallback)completion {
    return [self executeExecutable:executable
                         arguments:arguments
                       environment:environment
                         stdinData:nil
                      lineCallback:lineCallback
                        completion:completion];
}

+ (int)executeExecutable:(NSString *)executable
               arguments:(NSArray<NSString *> *)arguments
             environment:(NSDictionary<NSString *, NSString *> *)environment
               stdinData:(NSData *)stdinData
            lineCallback:(ISHShellLineCallback)lineCallback
              completion:(ISHShellCompletionCallback)completion {
    return [self executeExecutable:executable
                         arguments:arguments
                       environment:environment
                         stdinData:stdinData
                         fsContext:0
                      lineCallback:lineCallback
                        completion:completion];
}

+ (int)executeExecutable:(NSString *)executable
               arguments:(NSArray<NSString *> *)arguments
             environment:(NSDictionary<NSString *, NSString *> *)environment
               stdinData:(NSData *)stdinData
               fsContext:(uint64_t)fsContext
            lineCallback:(ISHShellLineCallback)lineCallback
              completion:(ISHShellCompletionCallback)completion {

    return [self executeExecutable:executable arguments:arguments environment:environment
                        stdinData:stdinData fsContext:fsContext process:[ISHShellProcess new]
                     lineCallback:lineCallback completion:completion];
}

+ (int)executeExecutable:(NSString *)executable
               arguments:(NSArray<NSString *> *)arguments
             environment:(NSDictionary<NSString *, NSString *> *)environment
               stdinData:(NSData *)stdinData
               fsContext:(uint64_t)fsContext
                 process:(ISHShellProcess *)process
            lineCallback:(ISHShellLineCallback)lineCallback
              completion:(ISHShellCompletionCallback)completion {
    if (!process || process.pid) return ISHShellExecutorErrorProcessCreationFailed;
    // Bail out if the iSH kernel hasn't booted yet. become_new_init_child()
    // calls pid_get_task(1) and then assert(init != NULL); on a non-booted
    // kernel that assert fires and the process crashes (seen as a SIGABRT
    // from __assert_rtn on a Caulk concurrent queue). Returning an error
    // lets the caller surface the condition instead of taking down the app.
    if (!ISHKernel.shared.isBooted) {
        NSLog(@"ISHShellExecutor: kernel not booted — refusing to execute %@", executable);
        return ISHShellExecutorErrorProcessCreationFailed;
    }

    // Validate and serialize argv before allocating a guest process. An
    // oversized argument must not silently drop the rest of a Node command.
    const char *exec_path = executable.UTF8String;
    if (!exec_path || !*exec_path) return ISHShellExecutorErrorExecFailed;
    const char *base = strrchr(exec_path, '/');
    bool is_node = strcmp(base ? base + 1 : exec_path, "node") == 0;
    char argv_buf[16384];
    size_t pos = 0;
    int exec_argc = 0;
    for (NSUInteger i = 0; i <= arguments.count; i++) {
        const char *str = i == 0 ? exec_path : arguments[i - 1].UTF8String;
        if (!ISHAppendArgument(argv_buf, sizeof(argv_buf), &pos, str)) {
            NSLog(@"ISHShellExecutor: argv too long");
            return ISHShellExecutorErrorExecFailed;
        }
        exec_argc++;
    }

    ISHShellExecutionContext *ctx = [[ISHShellExecutionContext alloc] init];
    ctx.lineCallback = lineCallback;
    ctx.completion = completion;
    ctx.startTime = [NSDate date];

    // Create pipes for stdout and stderr
    if (pipe([ctx stdoutPipe]) < 0 || pipe([ctx stderrPipe]) < 0) {
        NSLog(@"ISHShellExecutor: pipe() failed: %s", strerror(errno));
        [ctx cleanup];
        return ISHShellExecutorErrorProcessCreationFailed;
    }

    // Set read ends to non-blocking
    fcntl([ctx stdoutPipe][0], F_SETFL, O_NONBLOCK);
    fcntl([ctx stderrPipe][0], F_SETFL, O_NONBLOCK);

    struct task *saved_current = current;

    // Create new process
    int err = become_new_init_child();
    if (err < 0) {
        current = saved_current;
        [ctx cleanup];
        NSLog(@"ISHShellExecutor: become_new_init_child failed: %d", err);
        return ISHShellExecutorErrorProcessCreationFailed;
    }

    struct task *task = current;

    // Stamp the new task group with the caller-provided fs_context so the
    // fakefs path-translate hook can route this task's file operations
    // independently of other concurrently-running task groups. Inherited
    // verbatim by any process this task fork()s.
    if (fsContext != 0 && task->group != NULL) {
        task->group->fs_context = fsContext;
    }

    // Move the pipe ends into guest stdio. After a successful transfer
    // exactly one side owns the descriptor, including on a partial failure.
    int stdinPipe[2] = {-1, -1};
    if (stdinData) {
        if (pipe(stdinPipe) < 0) {
            NSLog(@"ISHShellExecutor[stdin]: pipe() failed: %s", strerror(errno));
            ISHRollbackChild(saved_current);
            [ctx cleanup];
            return ISHShellExecutorErrorProcessCreationFailed;
        }
    } else {
        stdinPipe[0] = open("/dev/null", O_RDONLY);
    }
    if (!ISHTransferStdio(task, 0, &stdinPipe[0]) ||
        !ISHTransferStdio(task, 1, &[ctx stdoutPipe][1]) ||
        !ISHTransferStdio(task, 2, &[ctx stderrPipe][1])) {
        NSLog(@"ISHShellExecutor: could not install guest stdio");
        if (stdinPipe[0] >= 0) close(stdinPipe[0]);
        if (stdinPipe[1] >= 0) close(stdinPipe[1]);
        ISHRollbackChild(saved_current);
        [ctx cleanup];
        return ISHShellExecutorErrorProcessCreationFailed;
    }

    // Build envp as a C buffer (NUL-separated, double-NUL terminated)
    // NSString truncates at first NUL so we must use a raw C buffer
    char envp_buf[8192];
    size_t envp_pos = 0;

#define ENVP_APPEND(s) do { \
    const char *_s = (s); \
    size_t _len = strlen(_s) + 1; \
    if (envp_pos + _len < sizeof(envp_buf) - 256) { \
        memcpy(envp_buf + envp_pos, _s, _len); \
        envp_pos += _len; \
    } \
} while(0)

    ENVP_APPEND("TERM=xterm-256color");
    ENVP_APPEND("HOME=/root");
    ENVP_APPEND("PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/bin");
    ENVP_APPEND("LANG=C.UTF-8");
    ENVP_APPEND("CHARSET=UTF-8");
    ENVP_APPEND("ENV=/etc/profile");
    ENVP_APPEND("OPENSSL_armcap=0");
    // Route browser-opening calls through the in-app WebKit preview.
    // Python's stdlib `webbrowser` module honours $BROWSER before probing
    // $DISPLAY, so setting it here lets `python -c "import webbrowser;
    // webbrowser.open(...)"` and similar non-login shell invocations reach
    // /usr/local/bin/psyche-open which emits an OSC marker parsed by the host.
    ENVP_APPEND("BROWSER=/usr/local/bin/psyche-open");

    // Inject device timezone so iSH userspace sees local time.
    // Use POSIX TZ format with a fixed name to avoid abbreviations like "GMT+8"
    // which contain +/- and confuse musl's TZ parser.
    {
        NSTimeZone *tz = [NSTimeZone systemTimeZone];
        NSInteger secs = tz.secondsFromGMT;
        NSInteger hrs  = secs / 3600;
        NSInteger mins = labs(secs % 3600) / 60;
        NSString *posixTZ;
        if (mins != 0) {
            posixTZ = [NSString stringWithFormat:@"LCL%+ld:%02ld",
                       (long)-hrs, (long)mins];
        } else {
            posixTZ = [NSString stringWithFormat:@"LCL%+ld",
                       (long)-hrs];
        }
        NSString *tzEnv = [NSString stringWithFormat:@"TZ=%@", posixTZ];
        ENVP_APPEND(tzEnv.UTF8String);
    }

    // Runtime compatibility env vars (matches xX_main_Xx.h / kernel/exec.c)
    ENVP_APPEND("GODEBUG=asyncpreemptoff=1");
    ENVP_APPEND("GOMAXPROCS=2");
    ENVP_APPEND("NO_COLOR=1");
    ENVP_APPEND("PYTHONMALLOC=malloc");
    ENVP_APPEND("PYTHONDONTWRITEBYTECODE=1");

    // Node-specific: LD_PRELOAD for zero_free.so
    if (is_node) {
        ENVP_APPEND("LD_PRELOAD=/lib/zero_free.so");
    }

    // Custom environment
    if (environment) {
        for (NSString *key in environment) {
            NSString *entry = [NSString stringWithFormat:@"%@=%@", key, environment[key]];
            ENVP_APPEND(entry.UTF8String);
        }
    }
    envp_buf[envp_pos] = '\0'; // double-NUL terminate

#undef ENVP_APPEND

    const char *envp = envp_buf;

    // Execute
    err = do_execve(exec_path, exec_argc, argv_buf, envp);
    if (err < 0) {
        if (stdinPipe[1] >= 0) close(stdinPipe[1]);
        ISHRollbackChild(saved_current);
        [ctx cleanup];
        NSLog(@"ISHShellExecutor: do_execve failed: %d", err);
        return ISHShellExecutorErrorExecFailed;
    }

    // A short command can exit on another thread before task_start returns.
    // Publish both reader reservations and the context before it can run.
    // become_new_init_child calls task_setsid. Pin before task_start so a
    // fast exit can never free and recycle the group during a pending Stop.
    ISHPinInitChild(task->pid);
    process.pid = task->pid;
    process.pgid = task->group->pgid;
    process.leader = task;
    ctx.process = process;
    ctx.guestPid = task->pid;
    ctx.result.pid = ctx.guestPid;
    [ctx reservePipeReaders];
    @synchronized(_activeExecutions) {
        _activeExecutions[@(ctx.guestPid)] = ctx;
    }
    err = task_start(task);
    if (err < 0) {
        [self unregisterContext:ctx];
        ISHUnpinInitChild(process.pid);
        process.pid = 0;
        [ctx releaseReader];
        [ctx releaseReader];
        if (stdinPipe[1] >= 0) close(stdinPipe[1]);
        ISHRollbackChild(saved_current);
        [ctx cleanup];
        NSLog(@"ISHShellExecutor: task_start failed: %d", err);
        return ISHShellExecutorErrorProcessCreationFailed;
    }
    current = saved_current;

    // Write stdinData to pipe in background, then close write end
    if (stdinData && stdinPipe[1] >= 0) {
        NSData *dataToWrite = [stdinData copy];
        int writeFd = stdinPipe[1];
        stdinPipe[1] = -1; // ownership transferred
        int guestPid = ctx.guestPid;
        NSLog(@"ISHShellExecutor[stdin]: scheduling stdinData write (%lu bytes) to fd=%d for pid=%d",
              (unsigned long)dataToWrite.length, writeFd, guestPid);
        dispatch_async(_readerQueue, ^{
            const uint8_t *bytes = dataToWrite.bytes;
            size_t remaining = dataToWrite.length;
            size_t totalWritten = 0;
            while (remaining > 0) {
                ssize_t written = write(writeFd, bytes, remaining);
                if (written <= 0) {
                    NSLog(@"ISHShellExecutor[stdin]: write returned %zd (errno=%d) for pid=%d, stopping", written, errno, guestPid);
                    break;
                }
                bytes += written;
                remaining -= written;
                totalWritten += written;
            }
            close(writeFd);
            NSLog(@"ISHShellExecutor[stdin]: pipe write complete and closed — wrote %zu/%lu bytes for pid=%d",
                  totalWritten, (unsigned long)dataToWrite.length, guestPid);
        });
    } else if (!stdinData) {
        NSLog(@"ISHShellExecutor[stdin]: stdin is /dev/null for pid=%d", ctx.guestPid);
    }

    // Start reader threads
    [self startReaderForPipe:[ctx stdoutPipe][0] context:ctx isStdErr:NO];
    [self startReaderForPipe:[ctx stderrPipe][0] context:ctx isStdErr:YES];

    return ctx.guestPid;
}

+ (ISHShellExecutionResult *)executeCommandSync:(NSString *)command
                                        timeout:(NSTimeInterval)timeout
                                   lineCallback:(ISHShellLineCallback)lineCallback {

    ISHShellExecutionContext *ctx = [[ISHShellExecutionContext alloc] init];
    ctx.lineCallback = lineCallback;
    ctx.waitSemaphore = dispatch_semaphore_create(0);
    ctx.startTime = [NSDate date];

    __block ISHShellExecutionResult *result = nil;

    ISHShellProcess *process = [ISHShellProcess new];
    int pid = [self executeCommand:command process:process
                      lineCallback:lineCallback
                        completion:^(ISHShellExecutionResult *execResult) {
        result = execResult;
        dispatch_semaphore_signal(ctx.waitSemaphore);
    }];

    if (pid < 0) {
        // Execution failed
        result = [[ISHShellExecutionResult alloc] init];
        result.error = (ISHShellExecutorError)pid;
        result.exitCode = -1;
        return result;
    }

    // Wait for completion or timeout
    dispatch_time_t waitTime = timeout > 0
        ? dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC))
        : DISPATCH_TIME_FOREVER;

    long waitResult = dispatch_semaphore_wait(ctx.waitSemaphore, waitTime);

    if (waitResult != 0) {
        // Timeout - kill the whole process group, not just the root pid.
        // [T-ish-thread-leak] SIGKILL to root alone leaves children + their
        // emu task threads spinning (gh-NNN leak). killProcessGroup sweeps the
        // pgid + descendants and escalates SIGTERM→SIGKILL.
        [self stopProcess:process finalize:NO];

        // Clean up HERE rather than waiting to be told the process died.
        //
        // This is the leak. The timeout path used
        // to kill and return, leaving every teardown step to the
        // ISHProcessExitedNotification that killProcessGroup was expected to
        // provoke. When that notification does not arrive — a task already
        // reaped as a zombie is skipped by the exit hook — nothing ever ran:
        // the context stayed in _activeExecutions, isCompleted stayed NO, and
        // both reader threads polled a dead pipe forever. Each timeout burned
        // two threads of a DISPATCH_QUEUE_CONCURRENT pool permanently, and
        // after roughly thirty of them no shell command could start at all,
        // with a device restart the only way back.
        //
        // Waiting on the notification was always the wrong shape: it makes
        // cleanup conditional on the cooperation of a process we have just
        // decided to kill. Now the timeout owns its own teardown, and the
        // notification (if it does arrive) is a no-op thanks to didFinalize.
        //
        // Killing first, finalising second is deliberate: the signals go out
        // while the pipes are still open, so anything the command wrote before
        // dying is still readable and lands in the result rather than being
        // discarded with the fds.
        NSLog(@"ISHShellExecutor[timeout]: pid=%d exceeded %.1fs — killed and cleaning up",
              pid, timeout);

        ISHShellExecutionContext *timedOutCtx;
        @synchronized(_activeExecutions) {
            timedOutCtx = _activeExecutions[@(pid)];
        }
        [self finalizeTimedOutPid:pid];

        // Prefer the finalised result: it carries whatever output the command
        // produced before the deadline. Only synthesise one if the context had
        // already gone (a normal exit that raced this timeout by microseconds).
        if (timedOutCtx.result) {
            result = timedOutCtx.result;
        } else {
            result = [[ISHShellExecutionResult alloc] init];
            result.error = ISHShellExecutorErrorTimeout;
            result.pid = pid;
            result.exitCode = -1;
            result.output = @"";
            result.errorOutput = @"";
        }
    }

    return result;
}

+ (BOOL)killProcess:(int)pid withSignal:(int)signal {
    struct siginfo_ info = SIGINFO_NIL;
    lock(&pids_lock);
    struct task *task = pid_get_task((dword_t)pid);
    if (task) {
        send_signal(task, signal, info);
    }
    unlock(&pids_lock);
    return task != NULL;
}

// Returns YES if `t` is `rootPid` or has `rootPid` somewhere in its parent
// chain. The caller must hold `pids_lock`. Bounded by MAX_PID to defend
// against a malformed parent cycle.
static BOOL ISHTaskIsDescendantOf(struct task *t, pid_t_ rootPid) {
    int hops = 0;
    while (t != NULL && hops < MAX_PID) {
        if (t->pid == rootPid) return YES;
        struct task *parent = t->parent;
        // Only walk to a parent the pid table
        // still vouches for.
        //
        // `task_destroy` zeroes the struct and defers the free, but it never
        // clears the `parent` pointer of the children it leaves behind. A
        // surviving child therefore keeps pointing at its dead parent, and
        // once `flush_deferred_frees` releases that block and malloc hands
        // the address to something else, the pointer is neither NULL nor
        // zeroed — it is another object's memory. Reading `->pid` off it
        // faulted (EXC_BAD_ACCESS at 0x7a8, 1.14(12), iOS 17.0).
        //
        // Re-deriving the parent through `pid_get_task` closes that: a
        // destroyed task's pid slot was set to NULL by `task_destroy`, and a
        // recycled slot returns a DIFFERENT pointer, which fails the identity
        // check below. Either way the walk stops instead of chasing freed
        // memory. Costs one table lookup per hop, on a path that already
        // scans MAX_PID entries.
        if (parent == NULL) return NO;
        pid_t_ parentPid = parent->pid;
        if (parentPid == 0 || parentPid >= MAX_PID) return NO;
        if (pid_get_task((dword_t)parentPid) != parent) return NO;
        t = parent;
        hops++;
    }
    return NO;
}

// Keep the launch handle (and thus the zombie PID reservation) through both
// passes. A new session cannot reuse this PGID while the reservation is live.
static void ISHSignalShell(ISHShellProcess *process, int signal) {
    pid_t_ pid = process.pid;
    pid_t_ pgid = process.pgid;
    if (pid <= 1 || pid > MAX_PID) return;
    struct siginfo_ info = SIGINFO_NIL;
    lock(&pids_lock);
    struct task *leader = process.leader;
    if (ISHShellLeaderMatches(pid, pgid, leader)) {
        for (int i = 2; i <= MAX_PID; i++) {
            struct task *task = pid_get_task(i);
            if (!task || !task->group) continue;
            // New job-control groups in this shell's session also survive
            // reparenting. Never sweep a shared init session or group.
            if (ISHShellGroupContains(leader, pgid, task) || (!leader->zombie && ISHTaskIsDescendantOf(task, pid)))
                send_signal(task, signal, info);
        }
    }
    unlock(&pids_lock);
}

+ (void)stopProcess:(ISHShellProcess *)process finalize:(BOOL)finalize {
    if (process.pid <= 1) return;
    ISHSignalShell(process, SIGTERM_);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC),
                   dispatch_get_global_queue(0, 0), ^{
        ISHSignalShell(process, SIGKILL_);
    });
    if (finalize) [self finalizeTimedOutPid:process.pid];
}

+ (void)killProcessGroup:(int)pid {
    ISHShellProcess *process;
    @synchronized(_activeExecutions) {
        process = _activeExecutions[@(pid)].process;
    }
    if (process) [self stopProcess:process finalize:NO];
}

#pragma mark - Finalisation

/// Finish a run exactly once: capture output, stop readers, release the
/// registry entry, fire the completion callback and wake any sync waiter.
///
/// Both completion paths funnel through here — the normal exit notification
/// and the timeout self-heal — because they genuinely race. A command that
/// exits microseconds before its deadline delivers ISHProcessExitedNotification
/// while executeCommandSync is already returning from a timed-out semaphore
/// wait. Before this, the timeout path did none of this work (that was the
/// leak); doing it in both places without a guard would instead double-invoke
/// the completion callback and double-signal the semaphore.
///
/// `didFinalize` is the guard, swapped under @synchronized(ctx) so only one
/// caller can ever proceed. It is deliberately NOT `isCompleted`: that flag
/// means "readers should stop" and is set at other times too.
+ (void)finalizeContext:(ISHShellExecutionContext *)ctx
               exitCode:(int)exitCode
                  error:(ISHShellExecutorError)error {
    if (!ctx) return;

    @synchronized(ctx) {
        if (ctx.didFinalize) return;
        ctx.didFinalize = YES;
    }

    // Tell readers to stop. Any that are mid-poll return within 500ms (the
    // poll timeout) and the last one out closes the pipes.
    ctx.isCompleted = YES;

    ctx.result.exitCode = exitCode;
    ctx.result.error = error;
    if (ctx.result.duration == 0) {
        ctx.result.duration = -[ctx.startTime timeIntervalSinceNow];
    }

    // Same lock the readers append under — see the heap-corruption note in
    // processDidExit. Taking it here keeps -copy from tearing NSMutableString's
    // storage against a concurrent appendString.
    NSString *outCopy;
    NSString *errCopy;
    @synchronized(ctx.stdoutBuffer) { outCopy = [ctx.stdoutBuffer copy]; }
    @synchronized(ctx.stderrBuffer) { errCopy = [ctx.stderrBuffer copy]; }
    ctx.result.output = outCopy ?: @"";
    ctx.result.errorOutput = errCopy ?: @"";

    [self unregisterContext:ctx];

    // Closes now only if the readers have already gone; otherwise the last
    // reader out does it. Never closes an fd that is still being polled.
    [ctx closePipesIfNoReaders];

    if (ctx.completion) {
        ctx.completion(ctx.result);
    }
    if (ctx.waitSemaphore) {
        dispatch_semaphore_signal(ctx.waitSemaphore);
    }
}

+ (void)finalizeTimedOutPid:(int)pid {
    ISHShellExecutionContext *ctx;
    @synchronized(_activeExecutions) {
        ctx = _activeExecutions[@(pid)];
    }
    if (!ctx) {
        // Already finalised — the command exited normally just before the
        // deadline, or this is a second call. Nothing to do.
        return;
    }
    NSLog(@"ISHShellExecutor[timeout]: finalising pid=%d after kill (readers=%d)",
          pid, ctx.liveReaders);
    [self finalizeContext:ctx exitCode:-1 error:ISHShellExecutorErrorTimeout];
}

/// A delayed drain must not remove a newer command that reused this pid.
+ (void)unregisterContext:(ISHShellExecutionContext *)ctx {
    @synchronized(_activeExecutions) {
        NSNumber *key = @(ctx.guestPid);
        if (_activeExecutions[key] == ctx) [_activeExecutions removeObjectForKey:key];
    }
}

#pragma mark - Process Exit Handling

// [T-ish-exit-status-decode] BEGIN decode-wait-status
/// The kernel's exit hook reports a raw wait(2) status, not an exit code:
/// `exit(n)` arrives as `n << 8` (kernel/exit.c sys_exit / sys_exit_group) and
/// a fatal signal as the signal number in the low 7 bits, plus 0x80 for a core
/// dump (kernel/signal.c do_exit_group(sig)). Shown raw, `exit 1` read as 256
/// and "command not found" (127) as 32512. Decode it the way a shell reports
/// `$?`: WEXITSTATUS for a normal exit, 128 + signal for a signal death.
/// Negative values are the executor's own sentinels (timeout / launch
/// failure) and pass through unchanged.
static int ISHDecodeWaitStatus(int status) {
    if (status < 0) return status;
    int low = status & 0x7f;
    if (low == 0) return (status >> 8) & 0xff;          // WIFEXITED  → WEXITSTATUS
    if (low == 0x7f) return 128 + ((status >> 8) & 0xff); // WIFSTOPPED → 128 + stop signal
    return 128 + low;                                    // WIFSIGNALED → 128 + WTERMSIG
}
// [T-ish-exit-status-decode] END decode-wait-status

+ (void)processDidExit:(NSNotification *)notification {
    int pid = [notification.userInfo[@"pid"] intValue];
    int rawStatus = [notification.userInfo[@"code"] intValue];
    int exitCode = ISHDecodeWaitStatus(rawStatus);

    ISHShellExecutionContext *ctx;
    @synchronized(_activeExecutions) {
        ctx = _activeExecutions[@(pid)];
        if (!ctx) return;
        // NOTE: intentionally NOT removed here. The removal now happens in
        // +finalizeContext:, after the drain window below. Removing it up
        // front left a ~200ms hole in which the sweeper could see no entry
        // for a run that had not finished, and in which a timeout could not
        // find the context it needed to finalise.
    }

    if (ctx.didFinalize) return;

    // Record duration immediately — the drain delay below must not be counted
    // as part of the command's runtime.
    ctx.result.duration = -[ctx.startTime timeIntervalSinceNow];
    NSUInteger outLen, errLen;
    @synchronized(ctx.stdoutBuffer) { outLen = ctx.stdoutBuffer.length; }
    @synchronized(ctx.stderrBuffer) { errLen = ctx.stderrBuffer.length; }
    NSLog(@"ISHShellExecutor[exit]: pid=%d exitCode=%d (raw status=%d) duration=%.2fs stdout=%lu stderr=%lu chars",
          pid, exitCode, rawStatus, ctx.result.duration,
          (unsigned long)outLen,
          (unsigned long)errLen);

    // Record exit state so the last pipe reader exiting on EOF can finalize
    // immediately (0ms delay). If both readers already finished draining,
    // finalize immediately on main queue (preserving FIFO after any queued
    // lineCallback blocks); otherwise keep the 200ms timer purely as a
    // fallback cap (e.g. if a background grandchild inherited the pipe).
    @synchronized(ctx) {
        ctx.pendingExitCode = exitCode;
        ctx.processExited = YES;
    }

    if (ctx.liveReaders <= 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self finalizeContext:ctx
                         exitCode:exitCode
                            error:ISHShellExecutorErrorNone];
        });
        return;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        [self finalizeContext:ctx
                     exitCode:exitCode
                        error:ISHShellExecutorErrorNone];
    });
}

#pragma mark - Pipe Reading

// NSString lengths are UTF-16 units. Drop a middle window in large chunks,
// so sustained output does not shift a megabyte for every short write.
// The next trim starts at exactly the same boundary and replaces the marker.
enum { ISHStreamLimit = 1 << 20, ISHLineLimit = 512 << 10 };
static void ISHTrimOutput(NSMutableString *buffer, NSUInteger limit) {
    if (buffer.length <= limit) return;
    NSUInteger start = limit / 4;
    NSUInteger end = buffer.length - limit / 2;
    if (CFStringIsSurrogateLowCharacter([buffer characterAtIndex:start])) start--;
    if (CFStringIsSurrogateLowCharacter([buffer characterAtIndex:end])) end++;
    [buffer replaceCharactersInRange:NSMakeRange(start, end - start)
                         withString:@"…[OUTPUT TRUNCATED] Pipe output omitted…"];
}

// Backpressure must apply before dispatch: even bounded transcripts can
// otherwise leave an unbounded number of batches queued on the main thread.
+ (void)deliverLines:(NSArray<NSString *> *)lines context:(ISHShellExecutionContext *)ctx
            isStdErr:(BOOL)isStdErr {
    if (!lines.count) return;
    dispatch_semaphore_t slots = ctx.callbackSlots;
    while (dispatch_semaphore_wait(slots, dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC))) {
        if (ctx.isCompleted) return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!ctx.isCompleted) {
            for (NSString *line in lines) ctx.lineCallback(line, isStdErr);
        }
        dispatch_semaphore_signal(slots);
    });
}

+ (void)startReaderForPipe:(int)fd context:(ISHShellExecutionContext *)ctx isStdErr:(BOOL)isStdErr {
    // The context reserved both readers before the guest became runnable.
    atomic_fetch_add_explicit(&_globalLiveReaders, 1, memory_order_relaxed);

    dispatch_async(_readerQueue, ^{
        @try {
            [self readPipe:fd context:ctx isStdErr:isStdErr];
        } @finally {
            // @finally so the count is right even if something above throws;
            // a reader that "leaked" only in the bookkeeping would keep the
            // pipes open forever, which is the bug being fixed here.
            int32_t remaining = atomic_fetch_sub_explicit(&_globalLiveReaders, 1, memory_order_relaxed) - 1;
            int32_t ctxRemaining = [ctx releaseReader];
            // Whoever leaves last closes the fds — by then nobody can poll
            // them. If the run was already finalised this is the close that
            // actually releases the descriptors. Using this reader's own
            // decrement result, so exactly one reader sees zero.
            if (ctxRemaining <= 0) {
                if (ctx.isCompleted) {
                    [ctx closePipesIfNoReaders];
                } else {
                    BOOL shouldFastFinalize = NO;
                    int code = 0;
                    @synchronized(ctx) {
                        if (ctx.processExited && !ctx.didFinalize) {
                            shouldFastFinalize = YES;
                            code = ctx.pendingExitCode;
                        }
                    }
                    if (shouldFastFinalize) {
                        // Both pipes reached EOF after process exit — finalize
                        // immediately rather than sleeping out the 200ms backstop.
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [self finalizeContext:ctx
                                         exitCode:code
                                            error:ISHShellExecutorErrorNone];
                        });
                    }
                }
            }
            if (remaining < 0) {
                NSLog(@"ISHShellExecutor[reader]: BUG — global reader count went negative (%d)", remaining);
            }
        }
    });
}

// [T-shell-utf8-partial-lead] UTF-8 decoding for guest output (GH #428).
//
// The reader used to try NSUTF8StringEncoding on the whole decodable chunk and,
// if that failed, re-decode the WHOLE chunk (up to 4 KB) as Latin-1. Output that
// merely began mid-character - `tail -c`, `head -c`, `dd`, `cut -b` on Chinese
// text - therefore came back as mojibake from its first byte to its last, and a
// model reading a long pasted .txt that way invented the answer. Decoding is now
// per character; only chunks that are clearly not text keep the Latin-1 view.

/// Length of the well-formed UTF-8 sequence at b[i] (Unicode Table 3-7: no
/// overlongs, no surrogates, nothing above U+10FFFF), or 0 if there is none.
static NSUInteger ISHUTF8SequenceLength(const uint8_t *b, NSUInteger i, NSUInteger len) {
    uint8_t c = b[i];
    if (c < 0x80) return 1;
    NSUInteger n;
    uint8_t lo = 0x80, hi = 0xBF;  // allowed range of the SECOND byte
    if (c >= 0xC2 && c <= 0xDF) n = 2;
    else if (c == 0xE0) { n = 3; lo = 0xA0; }
    else if ((c >= 0xE1 && c <= 0xEC) || c == 0xEE || c == 0xEF) n = 3;
    else if (c == 0xED) { n = 3; hi = 0x9F; }
    else if (c == 0xF0) { n = 4; lo = 0x90; }
    else if (c >= 0xF1 && c <= 0xF3) n = 4;
    else if (c == 0xF4) { n = 4; hi = 0x8F; }
    else return 0;
    if (i + n > len) return 0;
    if (b[i + 1] < lo || b[i + 1] > hi) return 0;
    for (NSUInteger k = 2; k < n; k++) {
        if ((b[i + k] & 0xC0) != 0x80) return 0;
    }
    return n;
}

/// Bytes an ill-formed sequence at b[i] spans, so a truncated character costs
/// ONE replacement: its lead byte plus the continuation bytes that follow it,
/// up to what the lead byte promised. A stray byte spans 1.
static NSUInteger ISHUTF8InvalidSpan(const uint8_t *b, NSUInteger i, NSUInteger len) {
    uint8_t c = b[i];
    NSUInteger want = (c >= 0xC2 && c <= 0xDF) ? 2 : (c >= 0xE0 && c <= 0xEF) ? 3 : (c >= 0xF0 && c <= 0xF4) ? 4 : 1;
    NSUInteger span = 1;
    while (span < want && i + span < len && (b[i + span] & 0xC0) == 0x80) span++;
    return span;
}

/// Decode one complete chunk (no sequence is still waiting for more bytes).
static NSString *ISHDecodeUTF8Chunk(const uint8_t *b, NSUInteger len) {
    if (len == 0) return @"";
    NSString *fast = [[NSString alloc] initWithBytes:b length:len encoding:NSUTF8StringEncoding];
    if (fast) return fast;

    // Output that starts mid-character: drop up to 3 orphan continuation bytes
    // (a UTF-8 character is at most 4 bytes, so at most 3 can be cut off).
    NSUInteger start = 0;
    while (start < len && start < 3 && (b[start] & 0xC0) == 0x80) start++;

    // Text or binary? Judged on what follows the orphans, so a short chunk that
    // only starts mid-character is not mistaken for binary. More than a quarter
    // invalid = not UTF-8 text (e.g. `cat` of an executable): keep the Latin-1
    // rendering such output always had, for the WHOLE chunk.
    // A character cut off by the END of the chunk (only at EOF, where nothing
    // is held back) is a truncation, not evidence of binary: it is not counted.
    NSUInteger invalid = 0;
    for (NSUInteger i = start; i < len; ) {
        NSUInteger n = ISHUTF8SequenceLength(b, i, len);
        if (n) { i += n; continue; }
        NSUInteger span = ISHUTF8InvalidSpan(b, i, len);
        BOOL truncatedAtEnd = (i + span == len) && b[i] >= 0xC2 && b[i] <= 0xF4;
        if (!truncatedAtEnd) invalid += span;
        i += span;
    }
    if (invalid * 4 > len - start) {
        return [[NSString alloc] initWithBytes:b length:len encoding:NSISOLatin1StringEncoding] ?: @"";
    }

    // Text with a few bad bytes: decode valid runs, one U+FFFD per bad sequence.
    NSMutableString *out = [NSMutableString stringWithCapacity:len];
    NSUInteger runStart = start, i = start;
    while (i < len) {
        NSUInteger n = ISHUTF8SequenceLength(b, i, len);
        if (n) { i += n; continue; }
        if (i > runStart) {
            NSString *run = [[NSString alloc] initWithBytes:b + runStart length:i - runStart encoding:NSUTF8StringEncoding];
            if (run) [out appendString:run];
        }
        [out appendString:@"\uFFFD"];
        i += ISHUTF8InvalidSpan(b, i, len);
        runStart = i;
    }
    if (len > runStart) {
        NSString *run = [[NSString alloc] initWithBytes:b + runStart length:len - runStart encoding:NSUTF8StringEncoding];
        if (run) [out appendString:run];
    }
    return out;
}

+ (NSString *)decodeShellOutputFromPending:(NSMutableData *)pending isFinal:(BOOL)isFinal {
    NSUInteger len = pending.length;
    if (len == 0) return @"";
    const uint8_t *b = (const uint8_t *)pending.bytes;
    NSUInteger take = len;
    if (!isFinal) {
        // Keep an incomplete trailing sequence for the next read (unchanged).
        take = [self lastCompleteUTF8Length:b length:len];
        if (take == 0) {
            // Nothing decodable before the tail. A lone, still-incomplete
            // character (a valid lead byte with fewer continuation bytes than it
            // needs) waits for the rest - the old code decoded it as Latin-1 on
            // the spot. Anything else (only orphan continuation bytes, an
            // invalid lead byte) cannot be completed: decode it now.
            uint8_t c = b[0];
            NSUInteger want = (c >= 0xC2 && c <= 0xDF) ? 2 : (c >= 0xE0 && c <= 0xEF) ? 3 : (c >= 0xF0 && c <= 0xF4) ? 4 : 0;
            if (want > len) return @"";
            take = len;
        }
    }
    NSString *text = ISHDecodeUTF8Chunk(b, take);
    [pending replaceBytesInRange:NSMakeRange(0, take) withBytes:NULL length:0];
    return text;
}

/// Return the length of the longest prefix that is valid UTF-8.
/// If trailing bytes form an incomplete multi-byte sequence, they are excluded.
+ (NSUInteger)lastCompleteUTF8Length:(const uint8_t *)bytes length:(NSUInteger)len {
    if (len == 0) return 0;
    // Walk backwards from the end to find an incomplete UTF-8 sequence.
    // UTF-8 continuation bytes are 10xxxxxx (0x80-0xBF).
    NSUInteger i = len;
    // Skip trailing continuation bytes
    while (i > 0 && (bytes[i - 1] & 0xC0) == 0x80) {
        i--;
    }
    if (i == 0) {
        // All continuation bytes with no leading byte — not valid UTF-8
        return 0;
    }
    // bytes[i-1] is either ASCII (0x00-0x7F) or a leading byte (0xC0-0xFF)
    uint8_t lead = bytes[i - 1];
    if ((lead & 0x80) == 0) {
        // ASCII byte — sequence is complete
        return len;
    }
    // Determine expected sequence length from the leading byte
    NSUInteger seqLen;
    if ((lead & 0xE0) == 0xC0) seqLen = 2;
    else if ((lead & 0xF0) == 0xE0) seqLen = 3;
    else if ((lead & 0xF8) == 0xF0) seqLen = 4;
    else return i - 1; // Invalid leading byte — exclude it
    // Count actual bytes in this sequence: leading byte + continuation bytes after it
    NSUInteger actualLen = len - (i - 1);
    if (actualLen >= seqLen) {
        // Sequence is complete
        return len;
    }
    // Incomplete sequence — exclude it
    return i - 1;
}

+ (void)readPipe:(int)fd context:(ISHShellExecutionContext *)ctx isStdErr:(BOOL)isStdErr {
    // 64 KB heap read buffer (0 stack pressure on 512 KB GCD worker stacks,
    // 16x fewer read() syscalls and UTF-8 decode passes on large output).
    static const size_t kReadBufSize = 65536;
    char *heapBuf = (char *)malloc(kReadBufSize);
    char fallbackBuf[4096];
    char *buffer = heapBuf ? heapBuf : fallbackBuf;
    size_t bufferCap = heapBuf ? kReadBufSize : sizeof(fallbackBuf);
    NSMutableString *lineBuffer = [NSMutableString string];
    NSMutableString *outputBuffer = isStdErr ? ctx.stderrBuffer : ctx.stdoutBuffer;
    NSMutableData *pendingBytes = [NSMutableData data];
    const char *streamName = isStdErr ? "stderr" : "stdout";
    int idlePollCount = 0; // consecutive poll timeouts with no data

    // Use poll() instead of non-blocking read + usleep for reliable EOF detection
    struct pollfd pfd = { .fd = fd, .events = POLLIN };

    // Backstop against a reader outliving every other mechanism.
    //
    // The loop below exits on isCompleted, EOF, or a poll/read error, which
    // covers every path we know of. This deadline exists for the ones we do
    // not: a thread stuck here is not merely idle, it holds a slot in a
    // concurrent GCD queue, and enough of them stop the app from running any
    // command at all. Bounding the loop turns "device needs a restart" into
    // "one command's tail output was truncated".
    //
    // Deliberately generous — this must never cut a legitimately long-running
    // command short. A build or a package install can quietly produce nothing
    // for a long time; ISHShellExecutorReaderMaxLifetime is far beyond any
    // timeout a caller passes, so in practice only a stranded reader reaches
    // it. Hitting it at all is a bug, so it logs loudly.
    NSDate *readerDeadline = [NSDate dateWithTimeIntervalSinceNow:
                              ISHShellExecutorReaderMaxLifetime];

    @try {
        while (!ctx.isCompleted) {
            if ([readerDeadline timeIntervalSinceNow] <= 0) {
                NSLog(@"ISHShellExecutor[reader]: %s hit the %.0fs lifetime cap for pid=%d "
                      @"(isCompleted=%d) — abandoning to protect the thread pool",
                      streamName, (double)ISHShellExecutorReaderMaxLifetime,
                      ctx.guestPid, ctx.isCompleted);
                break;
            }

            // poll with 500ms timeout so we periodically check isCompleted
            int pr = poll(&pfd, 1, 500);

            if (pr < 0) {
                if (errno == EINTR) continue;
                NSLog(@"ISHShellExecutor[reader]: %s poll error (errno=%d) for pid=%d", streamName, errno, ctx.guestPid);
                break; // poll error
            }

            if (pr == 0) {
                // Timeout — just loop back to check isCompleted
                idlePollCount++;
                // Log every 10s (20 x 500ms) of idle
                if (idlePollCount % 20 == 0) {
                    NSLog(@"ISHShellExecutor[reader]: %s idle for %ds, pid=%d still running (no output, no exit)",
                          streamName, idlePollCount / 2, ctx.guestPid);
                }
                continue;
            }

            idlePollCount = 0; // reset on any activity

            // POLLHUP/POLLERR without POLLIN means pipe closed
            if ((pfd.revents & (POLLHUP | POLLERR)) && !(pfd.revents & POLLIN)) {
                NSLog(@"ISHShellExecutor[reader]: %s pipe closed (revents=0x%x) for pid=%d", streamName, pfd.revents, ctx.guestPid);
                break;
            }

            ssize_t bytesRead = read(fd, buffer, bufferCap - 1);

            if (bytesRead > 0) {
                @autoreleasepool {
                    [pendingBytes appendBytes:buffer length:bytesRead];

                    // [T-shell-utf8-partial-lead] Decode what is complete; an
                    // incomplete trailing sequence stays in pendingBytes.
                    NSString *chunk = [self decodeShellOutputFromPending:pendingBytes isFinal:NO];

                    // Process complete lines
                    [self processChunk:chunk
                            lineBuffer:lineBuffer
                               context:ctx
                          outputBuffer:outputBuffer
                              isStdErr:isStdErr];
                }

            } else if (bytesRead == 0) {
                // EOF - pipe closed
                NSLog(@"ISHShellExecutor[reader]: %s EOF for pid=%d", streamName, ctx.guestPid);
                break;
            } else {
                if (errno == EAGAIN || errno == EWOULDBLOCK) {
                    continue; // spurious wakeup, poll again
                }
                NSLog(@"ISHShellExecutor[reader]: %s read error (errno=%d) for pid=%d", streamName, errno, ctx.guestPid);
                break;
            }
        }
    } @finally {
        free(heapBuf);
    }

    // Flush any remaining pending bytes (incomplete UTF-8 at EOF)
    if (pendingBytes.length > 0) {
        [self processChunk:[self decodeShellOutputFromPending:pendingBytes isFinal:YES]
                lineBuffer:lineBuffer context:ctx outputBuffer:outputBuffer isStdErr:isStdErr];
    }
    if (lineBuffer.length && ctx.lineCallback) {
        [self deliverLines:@[[lineBuffer copy]] context:ctx isStdErr:isStdErr];
    }
}

+ (NSString *)appendShellOutput:(NSString *)chunk
                       pending:(NSMutableString *)pending
                         lines:(NSMutableArray<NSString *> *)lines {
    // Everything left over from the previous read was already scanned. A
    // multi-megabyte line may span hundreds of reads before its first LF.
    NSUInteger searchStart = pending.length;
    [pending appendString:chunk];
    NSUInteger totalLen = pending.length;
    NSUInteger cursor = 0;
    while (searchStart < totalLen) {
        NSRange searchRange = NSMakeRange(searchStart, totalLen - searchStart);
        NSRange newlineRange = [pending rangeOfString:@"\n" options:NSLiteralSearch range:searchRange];
        if (newlineRange.location == NSNotFound) {
            break;
        }
        if (lines) {
            NSRange lineRange = NSMakeRange(cursor, newlineRange.location - cursor);
            [lines addObject:[pending substringWithRange:lineRange]];
        }
        cursor = searchStart = NSMaxRange(newlineRange);
    }

    if (cursor == 0) {
        ISHTrimOutput(pending, ISHLineLimit);
        return nil;
    }
    NSString *complete = [pending substringToIndex:cursor];
    [pending deleteCharactersInRange:NSMakeRange(0, cursor)];
    ISHTrimOutput(pending, ISHLineLimit);
    return complete;
}

+ (void)processChunk:(NSString *)chunk
          lineBuffer:(NSMutableString *)lineBuffer
             context:(ISHShellExecutionContext *)ctx
        outputBuffer:(NSMutableString *)outputBuffer
            isStdErr:(BOOL)isStdErr {
    if (chunk.length == 0) return;
    // Capture all decoded bytes independently of LF delivery. This preserves
    // the tail of a giant unterminated line even during a forced finalization.
    @synchronized(outputBuffer) {
        [outputBuffer appendString:chunk];
        ISHTrimOutput(outputBuffer, ISHStreamLimit);
    }
    if (!ctx.lineCallback) return;
    NSMutableArray<NSString *> *batchLines = [NSMutableArray array];
    [self appendShellOutput:chunk pending:lineBuffer lines:batchLines];
    [self deliverLines:batchLines context:ctx isStdErr:isStdErr];
}

@end
