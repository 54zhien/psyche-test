#import "LocalMusicBridge.h"

#if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
#import <objc/runtime.h>
#include <string.h>

// These declarations are confined to the explicitly enabled research build.
@protocol PSIdentifierSet <NSObject>
- (instancetype)initWithModelKind:(id)kind block:(void (^)(id))block;
- (void)setLibraryIdentifiersWithDatabaseID:(NSString *)database block:(void (^)(id))block;
- (void)setPersistentID:(long long)value;
- (long long)persistentID;
- (id<PSIdentifierSet>)library;
- (NSString *)databaseID;
@end

@protocol PSModelObject <NSObject>
+ (id)identityKind;
+ (id)genericObjectWithModelObject:(id)object;
- (instancetype)initWithIdentifiers:(id)identifiers;
- (id<PSIdentifierSet>)identifiers;
- (NSString *)uniqueIdentifier;
@end

@protocol PSModelChange <NSObject>
+ (instancetype)initWithEntityToPin:(id)entity defaultAction:(long long)action;
+ (instancetype)initWithEntityToUnPin:(id)entity;
+ (instancetype)initWithEntityToMove:(id)entity position:(long long)position;
- (void)setMediaLibrary:(MPMediaLibrary *)library;
- (void)setModelObject:(id)model;
- (void)setPlaylist:(id)playlist;
- (void)setParentPlaylist:(id)parent;
- (void)setPlaylistUserImage:(UIImage *)image;
- (void)setShouldCreatePlaylist:(BOOL)create;
- (NSOperation *)newOperationWithResponseHandler:(void (^)(void))handler;
- (NSOperation *)newOperationWithLocalPersistenceResponseHandler:(void (^)(void))local
                                        completeResponseHandler:(void (^)(void))complete;
@end

// Verify every nonstandard argument before crossing the Objective-C boundary.
static BOOL supports(id target, SEL selector, const char *types) {
    if (!target || ![target respondsToSelector:selector]) return NO;
    NSMethodSignature *sig = [target methodSignatureForSelector:selector];
    if (!sig || !types[0] || sig.methodReturnType[0] != types[0] ||
        sig.numberOfArguments != strlen(types) + 1) return NO;
    for (NSUInteger i = 1; types[i]; i++) {
        const char *actual = [sig getArgumentTypeAtIndex:i + 1];
        if (types[i] == '?') {
            if (strcmp(actual, "@?")) return NO;
        } else if (actual[0] != types[i] || actual[1]) {
            return NO;
        }
    }
    return YES;
}

@protocol PSCloudMusicSettings <NSObject>
+ (instancetype)sharedCloudController;
- (long long)cloudAddToPlaylistBehavior;
- (long long)favoriteSongAddToLibraryBehavior;
- (void)setCloudAddToPlaylistBehavior:(long long)value completionHandler:(void (^)(NSError *))completion;
- (void)setCloudFavoriteSongAddToLibraryBehavior:(long long)value completionHandler:(void (^)(NSError *))completion;
@end

static id<PSCloudMusicSettings> cloudSettings(void) {
    if (MPMediaLibrary.authorizationStatus != MPMediaLibraryAuthorizationStatusAuthorized) return nil;
    Class<PSCloudMusicSettings> cls = (Class)NSClassFromString(@"MPCloudController");
    return supports(cls, @selector(sharedCloudController), "@") ? [cls sharedCloudController] : nil;
}

static NSNumber *rawRule(id<PSCloudMusicSettings> controller, PSLocalLibraryRule rule) {
    SEL getter;
    switch (rule) {
        case PSLocalLibraryRulePlaylist:
            getter = @selector(cloudAddToPlaylistBehavior);
            break;
        case PSLocalLibraryRuleFavorite:
            getter = @selector(favoriteSongAddToLibraryBehavior);
            break;
        default: return nil;
    }
    if (!supports(controller, getter, "q") && !supports(controller, getter, "Q") &&
        !supports(controller, getter, "@")) return nil;
    id value = [(NSObject *)controller valueForKey:NSStringFromSelector(getter)];
    return [value isKindOfClass:NSNumber.class] ? value : nil;
}

static NSNumber *readRule(id<PSCloudMusicSettings> controller, PSLocalLibraryRule rule) {
    NSNumber *value = rawRule(controller, rule);
    return [value isEqualToNumber:@1] || [value isEqualToNumber:@2] ? value : nil;
}

static SEL ruleSetter(id<PSCloudMusicSettings> controller, PSLocalLibraryRule rule) {
    SEL setter;
    switch (rule) {
        case PSLocalLibraryRulePlaylist:
            setter = @selector(setCloudAddToPlaylistBehavior:completionHandler:);
            break;
        case PSLocalLibraryRuleFavorite:
            setter = @selector(setCloudFavoriteSongAddToLibraryBehavior:completionHandler:);
            break;
        default: return NULL;
    }
    return supports(controller, setter, "vq?") || supports(controller, setter, "vQ?") ? setter : NULL;
}

NSNumber *PSLocalReadRule(PSLocalLibraryRule rule) {
    @try { return readRule(cloudSettings(), rule); }
    @catch (__unused NSException *exception) { return nil; }
}

BOOL PSLocalCanChangeRule(PSLocalLibraryRule rule) {
    @try { return ruleSetter(cloudSettings(), rule) != NULL; }
    @catch (__unused NSException *exception) { return NO; }
}

@interface PSLocalRuleWrite ()
@property (atomic, readwrite, nullable, copy) NSNumber *succeeded;
@end
@implementation PSLocalRuleWrite
@end

PSLocalRuleWrite *PSLocalChangeRule(PSLocalLibraryRule rule, int64_t expected, int64_t desired) {
    @try {
        if (!((expected == 1 && desired == 2) || (expected == 2 && desired == 1))) return nil;
        id<PSCloudMusicSettings> controller = cloudSettings();
        SEL setter = ruleSetter(controller, rule);
        if (!setter || readRule(controller, rule).longLongValue != expected) return nil;
        PSLocalRuleWrite *result = [PSLocalRuleWrite new];
        void (^completion)(NSError *) = ^(NSError *error) {
            @synchronized (result) {
                if (!result.succeeded) result.succeeded = @(error == nil);
            }
        };
        NSInvocation *call = [NSInvocation invocationWithMethodSignature:[(NSObject *)controller methodSignatureForSelector:setter]];
        call.selector = setter;
        [call setArgument:&desired atIndex:2];
        [call setArgument:&completion atIndex:3];
        [call invokeWithTarget:controller];
        return result;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static NSString *databaseID(void) {
    id<PSModelObject> library = (id)MPMediaLibrary.defaultMediaLibrary;
    if (!supports(library, @selector(uniqueIdentifier), "@")) return nil;
    NSString *key = library.uniqueIdentifier;
    return [key isKindOfClass:NSString.class] && key.length ? key : nil;
}

NSString *PSLocalMusicDatabaseID(void) {
    @try {
        if (MPMediaLibrary.authorizationStatus != MPMediaLibraryAuthorizationStatusAuthorized) return nil;
        return [databaseID() copy];
    } @catch (__unused NSException *exception) { return nil; }
}

static NSString *methodInfo(id receiver, SEL selector) {
    Class owner = object_getClass(receiver);
    Method method = owner ? class_getInstanceMethod(owner, selector) : NULL;
    if (!method) return [NSStringFromSelector(selector) stringByAppendingString:@" —"];
    while (class_getSuperclass(owner) && class_getInstanceMethod(class_getSuperclass(owner), selector) == method) {
        owner = class_getSuperclass(owner);
    }
    return [NSString stringWithFormat:@"%@ %@ %s", NSStringFromClass(owner),
            NSStringFromSelector(selector), method_getTypeEncoding(method) ?: "?"];
}

NSString *PSLocalMusicCapabilities(void) {
    @try {
        if (MPMediaLibrary.authorizationStatus != MPMediaLibraryAuthorizationStatusAuthorized) return nil;
        MPMediaLibrary *library = MPMediaLibrary.defaultMediaLibrary;
        id controller = cloudSettings();
        NSArray *lines = @[
            NSProcessInfo.processInfo.operatingSystemVersionString,
            methodInfo(library, NSSelectorFromString(@"deleteItems:")),
            methodInfo(library, NSSelectorFromString(@"demoteMediaLibraryItemsToPlaylistOnlyTracks:removeOption:")),
            methodInfo(library, NSSelectorFromString(@"removePlaylist:")),
            methodInfo(controller, @selector(cloudAddToPlaylistBehavior)),
            methodInfo(controller, @selector(setCloudAddToPlaylistBehavior:completionHandler:)),
            methodInfo(controller, @selector(favoriteSongAddToLibraryBehavior)),
            methodInfo(controller, @selector(setCloudFavoriteSongAddToLibraryBehavior:completionHandler:)),
            [NSString stringWithFormat:@"playlist=%@  favorite=%@", rawRule(controller, PSLocalLibraryRulePlaylist) ?: @"?",
             rawRule(controller, PSLocalLibraryRuleFavorite) ?: @"?"]
        ];
        return [lines componentsJoinedByString:@"\n"];
    } @catch (__unused NSException *exception) { return nil; }
}

static id modelForRecord(NSString *type, uint64_t pid) {
    if (!pid || MPMediaLibrary.authorizationStatus != MPMediaLibraryAuthorizationStatusAuthorized) return nil;
    NSString *database = databaseID();
    Class<PSModelObject> kindClass = (Class)NSClassFromString([type stringByAppendingString:@"Kind"]);
    if (!database || !supports(kindClass, @selector(identityKind), "@")) return nil;
    id kind = [kindClass identityKind];
    id<PSIdentifierSet> allocated = [NSClassFromString(@"MPIdentifierSet") alloc];
    if (!kind || !supports(allocated, @selector(initWithModelKind:block:), "@@?")) return nil;
    id<PSIdentifierSet> identifiers = [allocated initWithModelKind:kind block:^(id<PSIdentifierSet> values) {
        if (!supports(values, @selector(setLibraryIdentifiersWithDatabaseID:block:), "v@?")) return;
        [values setLibraryIdentifiersWithDatabaseID:database block:^(id<PSIdentifierSet> local) {
            if (supports(local, @selector(setPersistentID:), "vq")) [local setPersistentID:(long long)pid];
        }];
    }];
    id<PSModelObject> object = [NSClassFromString(type) alloc];
    if (!supports(object, @selector(initWithIdentifiers:), "@@") || !identifiers) return nil;
    object = [object initWithIdentifiers:identifiers];
    if (!supports(object, @selector(identifiers), "@")) return nil;
    id<PSIdentifierSet> ids = object.identifiers;
    if (!supports(ids, @selector(library), "@")) return nil;
    id<PSIdentifierSet> local = ids.library;
    if (!supports(local, @selector(persistentID), "q") || !supports(local, @selector(databaseID), "@") ||
        (uint64_t)local.persistentID != pid || ![local.databaseID isEqualToString:database]) return nil;
    return object;
}

static NSOperationQueue *mutationQueue(void) {
    static NSOperationQueue *queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = [NSOperationQueue new];
        queue.name = @"Psyche.Music.LocalChanges";
        queue.maxConcurrentOperationCount = 1;
    });
    return queue;
}

BOOL PSLocalModelBusy(void) {
    return mutationQueue().operationCount != 0;
}

static BOOL submit(id<PSModelChange> change, BOOL editing) {
    if (!change || MPMediaLibrary.authorizationStatus != MPMediaLibraryAuthorizationStatusAuthorized) return NO;
    NSOperation *operation;
    if (editing) {
        if (!supports(change, @selector(newOperationWithLocalPersistenceResponseHandler:completeResponseHandler:), "@??")) return NO;
        operation = [change newOperationWithLocalPersistenceResponseHandler:^{} completeResponseHandler:^{}];
    } else {
        if (!supports(change, @selector(newOperationWithResponseHandler:), "@?")) return NO;
        operation = [change newOperationWithResponseHandler:^{}];
    }
    if (![operation isKindOfClass:NSOperation.class] || operation.isCancelled || operation.isFinished ||
        operation.isExecuting || !operation.isReady || operation.dependencies.count) return NO;
    @synchronized (mutationQueue()) {
        if (PSLocalModelBusy()) return NO;
        [mutationQueue() addOperation:operation];
    }
    return YES;
}

BOOL PSLocalDeleteFolder(MPMediaPlaylist *folder) {
    @try {
        if (!PSLocalCanDeleteFolder(folder) || folder.count || folder.items.count) return NO;
        id model = modelForRecord(@"MPModelPlaylist", folder.persistentID);
        id<PSModelChange> change = [NSClassFromString(@"MPModelLibraryDeleteEntityChangeRequest") new];
        if (!model || !supports(change, @selector(setModelObject:), "v@")) return NO;
        [change setModelObject:model];
        return submit(change, NO);
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

static id<PSModelChange> editRequest(MPMediaPlaylist *playlist) {
    if (!PSLocalCanOrganize(playlist)) return nil;
    id model = modelForRecord(@"MPModelPlaylist", playlist.persistentID);
    id<PSModelChange> change = [NSClassFromString(@"MPModelLibraryPlaylistEditChangeRequest") new];
    if (!model || !supports(change, @selector(setPlaylist:), "v@") ||
        !supports(change, @selector(setMediaLibrary:), "v@") ||
        !supports(change, @selector(setShouldCreatePlaylist:), "vB")) return nil;
    [change setMediaLibrary:MPMediaLibrary.defaultMediaLibrary];
    [change setShouldCreatePlaylist:NO];
    [change setPlaylist:model];
    return change;
}

BOOL PSLocalMovePlaylist(MPMediaPlaylist *playlist, MPMediaPlaylist *folder) {
    @try {
        if (!PSLocalFolder(folder) || folder.persistentID == playlist.persistentID) return NO;
        id<PSModelChange> change = editRequest(playlist);
        id target = modelForRecord(@"MPModelPlaylist", folder.persistentID);
        if (!target || !supports(change, @selector(setParentPlaylist:), "v@")) return NO;
        [change setParentPlaylist:target];
        return submit(change, YES);
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

BOOL PSLocalSetCover(MPMediaPlaylist *playlist, UIImage *image) {
    @try {
        id<PSModelChange> change = editRequest(playlist);
        if (!image.CGImage || !supports(change, @selector(setPlaylistUserImage:), "v@")) return NO;
        [change setPlaylistUserImage:image];
        return submit(change, YES);
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

@protocol PSPinQuery <NSObject>
- (instancetype)initWithProperties:(NSArray *)keys relationships:(NSDictionary *)relationships;
- (void)setMediaLibrary:(MPMediaLibrary *)library;
- (void)setItemKind:(id)kind;
- (void)setItemProperties:(id)properties;
- (void)performWithResponseHandler:(void (^)(id, NSError *))handler;
- (id<PSPinQuery>)results;
- (long long)numberOfSections;
- (long long)numberOfItemsInSection:(long long)section;
- (id<PSPinQuery>)itemAtIndexPath:(NSIndexPath *)index;
- (long long)pinnedEntityPersistentID;
- (long long)position;
@end

extern NSString * const MPModelPropertyLibraryPinEntityPersistentID __attribute__((weak_import));
extern NSString * const MPModelPropertyLibraryPinEntityType __attribute__((weak_import));
extern NSString * const MPModelPropertyLibraryPinPosition __attribute__((weak_import));
extern NSString * const MPModelRelationshipLibraryPinSong __attribute__((weak_import));
extern NSString * const MPModelRelationshipLibraryPinAlbum __attribute__((weak_import));
extern NSString * const MPModelRelationshipLibraryPinArtist __attribute__((weak_import));
extern NSString * const MPModelRelationshipLibraryPinPlaylist __attribute__((weak_import));

@interface PSLocalPin ()
@property (nonatomic) uint64_t recordID;
@property (nonatomic) int64_t position;
@property (nonatomic, copy) NSString *kind;
@end

@implementation PSLocalPin
@end

static NSArray<NSString *> *kinds(void) {
    return @[@"song", @"album", @"artist", @"playlist"];
}

static NSArray<PSLocalPin *> *pinRecords(id<PSPinQuery> response) {
    if (!supports(response, @selector(results), "@")) return nil;
    id<PSPinQuery> results = response.results;
    if (!supports(results, @selector(numberOfSections), "q") ||
        !supports(results, @selector(numberOfItemsInSection:), "qq") ||
        !supports(results, @selector(itemAtIndexPath:), "@@")) return nil;
    NSMutableArray *values = [NSMutableArray array];
    long long count = results.numberOfSections;
    for (long long s = 0; s < count; s++) {
        long long total = [results numberOfItemsInSection:s];
        for (long long i = 0; i < total; i++) {
            id<PSPinQuery> item = [results itemAtIndexPath:[NSIndexPath indexPathForItem:i inSection:s]];
            if (!supports(item, @selector(pinnedEntityPersistentID), "q") ||
                !supports(item, @selector(position), "q") || !item.pinnedEntityPersistentID) return nil;
            PSLocalPin *record = [PSLocalPin new];
            record.recordID = (uint64_t)item.pinnedEntityPersistentID;
            record.position = item.position;
            for (NSString *kind in kinds()) {
                id entity = [(NSObject *)item valueForKey:kind];
                if (!entity) continue;
                NSString *name = [@"MPModel" stringByAppendingString:kind.capitalizedString];
                if (record.kind || ![entity isKindOfClass:NSClassFromString(name)]) return nil;
                record.kind = kind;
            }
            if (!record.kind) return nil;
            [values addObject:record];
        }
    }
    return values;
}

static id pinProperties(void) {
    if (!&MPModelPropertyLibraryPinEntityPersistentID || !&MPModelPropertyLibraryPinEntityType ||
        !&MPModelPropertyLibraryPinPosition || !&MPModelRelationshipLibraryPinSong ||
        !&MPModelRelationshipLibraryPinAlbum || !&MPModelRelationshipLibraryPinArtist ||
        !&MPModelRelationshipLibraryPinPlaylist) return nil;
    NSArray *keys = @[MPModelPropertyLibraryPinEntityPersistentID, MPModelPropertyLibraryPinEntityType,
                      MPModelPropertyLibraryPinPosition];
    id<PSPinQuery> properties = [NSClassFromString(@"MPPropertySet") alloc];
    if (!supports(properties, @selector(initWithProperties:relationships:), "@@@")) return nil;
    NSMutableDictionary *links = [NSMutableDictionary dictionary];
    for (NSString *key in @[MPModelRelationshipLibraryPinSong, MPModelRelationshipLibraryPinAlbum,
                            MPModelRelationshipLibraryPinArtist, MPModelRelationshipLibraryPinPlaylist]) {
        id<PSPinQuery> empty = [NSClassFromString(@"MPPropertySet") alloc];
        links[key] = [empty initWithProperties:@[] relationships:@{}];
    }
    return [properties initWithProperties:keys relationships:links];
}

void PSReadLocalPins(void (^completion)(NSArray<PSLocalPin *> *)) {
    NSObject *lock = [NSObject new];
    __block BOOL finished = NO;
    void (^finish)(NSArray *) = ^(NSArray *result) {
        @synchronized (lock) {
            if (finished) return;
            finished = YES;
        }
        completion(result);
    };
    @try {
        Class<PSModelObject> kind = (Class)NSClassFromString(@"MPModelLibraryPinKind");
        id<PSPinQuery> request = [NSClassFromString(@"MPModelLibraryRequest") new];
        if (MPMediaLibrary.authorizationStatus != MPMediaLibraryAuthorizationStatusAuthorized ||
            !supports(kind, @selector(identityKind), "@") || !supports(request, @selector(setItemKind:), "v@") ||
            !supports(request, @selector(setMediaLibrary:), "v@") ||
            !supports(request, @selector(setItemProperties:), "v@") ||
            !supports(request, @selector(performWithResponseHandler:), "v?")) { finish(nil); return; }
        id props = pinProperties();
        id identity = [kind identityKind];
        if (!props || !identity) { finish(nil); return; }
        [request setMediaLibrary:MPMediaLibrary.defaultMediaLibrary];
        [request setItemKind:identity];
        [request setItemProperties:props];
        [request performWithResponseHandler:^(id response, NSError *error) {
            @try {
                finish(error ? nil : pinRecords(response));
            } @catch (__unused NSException *exception) {
                finish(nil);
            }
        }];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC),
                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ finish(nil); });
    } @catch (__unused NSException *exception) {
        finish(nil);
    }
}

BOOL PSChangeLocalPin(PSLocalPinAction action, NSString *kind, uint64_t recordID, int64_t position) {
    @try {
        if (![kinds() containsObject:kind]) return NO;
        NSString *name = [@"MPModel" stringByAppendingString:kind.capitalizedString];
        id model = modelForRecord(name, recordID);
        Class<PSModelObject> wrapper = (Class)NSClassFromString(@"MPModelGenericObject");
        if (!model || !supports(wrapper, @selector(genericObjectWithModelObject:), "@@")) return NO;
        id entity = [wrapper genericObjectWithModelObject:model];
        if (!entity) return NO;
        Class<PSModelChange> factory = (Class)NSClassFromString(@"MPModelLibraryPinnedEntityChangeRequest");
        id<PSModelChange> change = nil;
        switch (action) {
            case PSLocalPinActionPin:
                if (!supports(factory, @selector(initWithEntityToPin:defaultAction:), "@@q")) return NO;
                change = [factory initWithEntityToPin:entity defaultAction:0];
                break;
            case PSLocalPinActionUnpin:
                if (!supports(factory, @selector(initWithEntityToUnPin:), "@@")) return NO;
                change = [factory initWithEntityToUnPin:entity];
                break;
            case PSLocalPinActionMove:
                if (!supports(factory, @selector(initWithEntityToMove:position:), "@@q")) return NO;
                change = [factory initWithEntityToMove:entity position:position];
                break;
        }
        return submit(change, NO);
    } @catch (__unused NSException *exception) {
        return NO;
    }
}
#endif
