#import "LocalMusicBridge.h"

#if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
#import "PSMusicSecrets.h"
#import <objc/runtime.h>
#include <string.h>

typedef void (^PSMObjectBlock)(id);

static id cloudSettings(void) {
    if (MPMediaLibrary.authorizationStatus != MPMediaLibraryAuthorizationStatusAuthorized) return nil;
    Class cls = PSMSecretClass(PSMClsCloudController);
    SEL selector = PSMSecretSelector(PSMSelSharedCloudController);
    if (!cls || !selector || !PSMSupports((id)cls, selector, "@")) return nil;
    id controller = nil;
    return PSMSendId((id)cls, selector, &controller) ? controller : nil;
}

static NSNumber *rawRule(id controller, PSLocalLibraryRule rule) {
    SEL getter;
    switch (rule) {
        case PSLocalLibraryRulePlaylist:
            getter = PSMSecretSelector(PSMSelCloudPlaylistBehavior);
            break;
        case PSLocalLibraryRuleFavorite:
            getter = PSMSecretSelector(PSMSelFavoriteBehavior);
            break;
        default: return nil;
    }
    if (!PSMSupports(controller, getter, "q") && !PSMSupports(controller, getter, "Q") &&
        !PSMSupports(controller, getter, "@")) return nil;
    id value = [(NSObject *)controller valueForKey:NSStringFromSelector(getter)];
    return [value isKindOfClass:NSNumber.class] ? value : nil;
}

static NSNumber *readRule(id controller, PSLocalLibraryRule rule) {
    NSNumber *value = rawRule(controller, rule);
    return [value isEqualToNumber:@1] || [value isEqualToNumber:@2] ? value : nil;
}

static SEL ruleSetter(id controller, PSLocalLibraryRule rule) {
    SEL setter;
    switch (rule) {
        case PSLocalLibraryRulePlaylist:
            setter = PSMSecretSelector(PSMSelSetCloudPlaylistBehavior);
            break;
        case PSLocalLibraryRuleFavorite:
            setter = PSMSecretSelector(PSMSelSetFavoriteBehavior);
            break;
        default: return NULL;
    }
    return PSMSupports(controller, setter, "vq?") || PSMSupports(controller, setter, "vQ?") ? setter : NULL;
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
        id controller = cloudSettings();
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
    id library = (id)MPMediaLibrary.defaultMediaLibrary;
    SEL selector = PSMSecretSelector(PSMSelUniqueIdentifier);
    if (!library || !selector || !PSMSupports(library, selector, "@")) return nil;
    NSString *key = nil;
    if (!PSMSendId(library, selector, &key)) return nil;
    return [key isKindOfClass:NSString.class] && key.length ? key : nil;
}

NSString *PSLocalMusicDatabaseID(void) {
    @try {
        if (MPMediaLibrary.authorizationStatus != MPMediaLibraryAuthorizationStatusAuthorized) return nil;
        return [databaseID() copy];
    } @catch (__unused NSException *exception) { return nil; }
}

static NSString *methodInfo(id receiver, SEL selector) {
    if (!selector) return @"? —";
    Class owner = receiver ? object_getClass(receiver) : Nil;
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
            methodInfo(library, PSMSecretSelector(PSMSelDeleteItems)),
            methodInfo(library, PSMSecretSelector(PSMSelDemoteItems)),
            methodInfo(library, PSMSecretSelector(PSMSelRemovePlaylist)),
            methodInfo(controller, PSMSecretSelector(PSMSelCloudPlaylistBehavior)),
            methodInfo(controller, PSMSecretSelector(PSMSelSetCloudPlaylistBehavior)),
            methodInfo(controller, PSMSecretSelector(PSMSelFavoriteBehavior)),
            methodInfo(controller, PSMSecretSelector(PSMSelSetFavoriteBehavior)),
            [NSString stringWithFormat:@"playlist=%@  favorite=%@", rawRule(controller, PSLocalLibraryRulePlaylist) ?: @"?",
             rawRule(controller, PSLocalLibraryRuleFavorite) ?: @"?"]
        ];
        return [lines componentsJoinedByString:@"\n"];
    } @catch (__unused NSException *exception) { return nil; }
}

static id modelForRecord(NSString *type, uint64_t pid) {
    if (!pid || MPMediaLibrary.authorizationStatus != MPMediaLibraryAuthorizationStatusAuthorized) return nil;
    NSString *database = databaseID();
    NSString *kindSuffix = PSMSecretString(PSMStrKindSuffix);
    if (!database || !type || !kindSuffix) return nil;
    Class kindClass = PSMClassNamed([type stringByAppendingString:kindSuffix]);
    SEL identitySelector = PSMSecretSelector(PSMSelIdentityKind);
    if (!kindClass || !identitySelector || !PSMSupports((id)kindClass, identitySelector, "@")) return nil;
    id kind = nil;
    if (!PSMSendId((id)kindClass, identitySelector, &kind) || !kind) return nil;

    Class identifierSetClass = PSMSecretClass(PSMClsIdentifierSet);
    SEL initSelector = PSMSecretSelector(PSMSelInitWithModelKind);
    SEL setDatabaseSelector = PSMSecretSelector(PSMSelSetLibraryIdentifiers);
    SEL setPersistentSelector = PSMSecretSelector(PSMSelSetPersistentID);
    if (!identifierSetClass || !initSelector || !setDatabaseSelector || !setPersistentSelector) return nil;
    __block BOOL configured = YES;
    PSMObjectBlock configure = ^(id values) {
        if (!PSMSupports(values, setDatabaseSelector, "v@?")) {
            configured = NO;
            return;
        }
        IMP setDatabaseIMP = PSMIMP(values, setDatabaseSelector);
        if (!setDatabaseIMP) {
            configured = NO;
            return;
        }
        void (*setDatabase)(id, SEL, id, PSMObjectBlock) =
            PSM_CAST_IMP(void (*)(id, SEL, id, PSMObjectBlock), setDatabaseIMP);
        setDatabase(values, setDatabaseSelector, database, ^(id local) {
            if (!PSMSupports(local, setPersistentSelector, "vq")) {
                configured = NO;
                return;
            }
            if (!PSMSendVoidLongLong(local, setPersistentSelector, (long long)pid)) configured = NO;
        });
    };
    id identifiers = PSMCreateWithObjectAndBlock(identifierSetClass, initSelector, "@@?", kind, configure);
    if (!identifiers || !configured) return nil;

    Class modelClass = PSMClassNamed(type);
    SEL initWithIdentifiersSelector = PSMSecretSelector(PSMSelInitWithIdentifiers);
    if (!modelClass || !initWithIdentifiersSelector) return nil;
    id object = PSMCreateWithObject(modelClass, initWithIdentifiersSelector, "@@", identifiers);
    if (!object) return nil;

    SEL identifiersSelector = PSMSecretSelector(PSMSelIdentifiers);
    SEL librarySelector = PSMSecretSelector(PSMSelLibrary);
    SEL localPIDSelector = PSMSecretSelector(PSMSelPersistentID);
    SEL localDatabaseSelector = PSMSecretSelector(PSMSelDatabaseID);
    if (!identifiersSelector || !librarySelector || !localPIDSelector || !localDatabaseSelector) return nil;
    if (!PSMSupports(object, identifiersSelector, "@")) return nil;
    id ids = nil;
    if (!PSMSendId(object, identifiersSelector, &ids) || !ids) return nil;
    if (!PSMSupports(ids, librarySelector, "@")) return nil;
    id local = nil;
    if (!PSMSendId(ids, librarySelector, &local) || !local) return nil;
    if (!PSMSupports(local, localPIDSelector, "q") || !PSMSupports(local, localDatabaseSelector, "@")) return nil;
    long long localPID = 0;
    if (!PSMSendLongLong(local, localPIDSelector, &localPID) || (uint64_t)localPID != pid) return nil;
    NSString *localDatabase = nil;
    if (!PSMSendId(local, localDatabaseSelector, &localDatabase) || !localDatabase) return nil;
    if (![localDatabase isKindOfClass:NSString.class] || ![localDatabase isEqualToString:database]) return nil;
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

static BOOL submit(id change, BOOL editing) {
    if (!change || MPMediaLibrary.authorizationStatus != MPMediaLibraryAuthorizationStatusAuthorized) return NO;
    NSOperation *operation = nil;
    if (editing) {
        SEL selector = PSMSecretSelector(PSMSelNewOperationLocal);
        if (!selector || !PSMSupports(change, selector, "@??")) return NO;
        operation = PSMSendNewTwoBlocks(change, selector, ^{}, ^{});
    } else {
        SEL selector = PSMSecretSelector(PSMSelNewOperation);
        if (!selector || !PSMSupports(change, selector, "@?")) return NO;
        operation = PSMSendNewBlock(change, selector, ^{});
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
        id model = modelForRecord(PSMSecretString(PSMClsModelPlaylist), folder.persistentID);
        Class requestClass = PSMSecretClass(PSMClsDeleteRequest);
        SEL setModelSelector = PSMSecretSelector(PSMSelSetModelObject);
        if (!model || !requestClass || !setModelSelector) return NO;
        id change = [(id)requestClass new];
        if (!change || !PSMSupports(change, setModelSelector, "v@")) return NO;
        if (!PSMSendVoidId(change, setModelSelector, model)) return NO;
        return submit(change, NO);
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

static id editRequest(MPMediaPlaylist *playlist) {
    if (!PSLocalCanOrganize(playlist)) return nil;
    id model = modelForRecord(PSMSecretString(PSMClsModelPlaylist), playlist.persistentID);
    Class requestClass = PSMSecretClass(PSMClsPlaylistEditRequest);
    if (!model || !requestClass) return nil;
    id change = [(id)requestClass new];
    SEL setPlaylistSelector = PSMSecretSelector(PSMSelSetPlaylist);
    SEL setLibrarySelector = PSMSecretSelector(PSMSelSetMediaLibrary);
    SEL setCreateSelector = PSMSecretSelector(PSMSelSetShouldCreatePlaylist);
    if (!change || !setPlaylistSelector || !setLibrarySelector || !setCreateSelector ||
        !PSMSupports(change, setPlaylistSelector, "v@") ||
        !PSMSupports(change, setLibrarySelector, "v@") ||
        !PSMSupports(change, setCreateSelector, "vB")) return nil;
    if (!PSMSendVoidId(change, setLibrarySelector, MPMediaLibrary.defaultMediaLibrary)) return nil;
    if (!PSMSendVoidBool(change, setCreateSelector, NO)) return nil;
    if (!PSMSendVoidId(change, setPlaylistSelector, model)) return nil;
    return change;
}

BOOL PSLocalMovePlaylist(MPMediaPlaylist *playlist, MPMediaPlaylist *folder) {
    @try {
        if (!PSLocalFolder(folder) || folder.persistentID == playlist.persistentID) return NO;
        id change = editRequest(playlist);
        id target = modelForRecord(PSMSecretString(PSMClsModelPlaylist), folder.persistentID);
        SEL setParentSelector = PSMSecretSelector(PSMSelSetParentPlaylist);
        if (!change || !target || !setParentSelector || !PSMSupports(change, setParentSelector, "v@")) return NO;
        if (!PSMSendVoidId(change, setParentSelector, target)) return NO;
        return submit(change, YES);
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

BOOL PSLocalSetCover(MPMediaPlaylist *playlist, UIImage *image) {
    @try {
        id change = editRequest(playlist);
        SEL setImageSelector = PSMSecretSelector(PSMSelSetPlaylistUserImage);
        if (!change || !image.CGImage || !setImageSelector || !PSMSupports(change, setImageSelector, "v@")) return NO;
        if (!PSMSendVoidId(change, setImageSelector, image)) return NO;
        return submit(change, YES);
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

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

static NSArray<PSLocalPin *> *pinRecords(id response) {
    SEL resultsSelector = PSMSecretSelector(PSMSelResults);
    SEL sectionsSelector = PSMSecretSelector(PSMSelNumberOfSections);
    SEL itemsSelector = PSMSecretSelector(PSMSelNumberOfItemsInSection);
    SEL itemSelector = PSMSecretSelector(PSMSelItemAtIndexPath);
    SEL pinnedSelector = PSMSecretSelector(PSMSelPinnedEntityPersistentID);
    SEL positionSelector = PSMSecretSelector(PSMSelPosition);
    if (!resultsSelector || !sectionsSelector || !itemsSelector || !itemSelector ||
        !pinnedSelector || !positionSelector || !PSMSupports(response, resultsSelector, "@")) return nil;
    id results = nil;
    if (!PSMSendId(response, resultsSelector, &results) || !results) return nil;
    if (!PSMSupports(results, sectionsSelector, "q") ||
        !PSMSupports(results, itemsSelector, "qq") ||
        !PSMSupports(results, itemSelector, "@@")) return nil;
    NSMutableArray *values = [NSMutableArray array];
    long long count = 0;
    if (!PSMSendLongLong(results, sectionsSelector, &count)) return nil;
    for (long long s = 0; s < count; s++) {
        long long total = 0;
        if (!PSMSendLongLongLongLong(results, itemsSelector, s, &total)) return nil;
        for (long long i = 0; i < total; i++) {
            id item = nil;
            if (!PSMSendIdId(results, itemSelector, [NSIndexPath indexPathForItem:i inSection:s], &item) || !item) return nil;
            if (!PSMSupports(item, pinnedSelector, "q") || !PSMSupports(item, positionSelector, "q")) return nil;
            long long pinned = 0;
            if (!PSMSendLongLong(item, pinnedSelector, &pinned) || !pinned) return nil;
            long long position = 0;
            if (!PSMSendLongLong(item, positionSelector, &position)) return nil;
            PSLocalPin *record = [PSLocalPin new];
            record.recordID = (uint64_t)pinned;
            record.position = position;
            for (NSString *kind in kinds()) {
                id entity = [(NSObject *)item valueForKey:kind];
                if (!entity) continue;
                NSString *prefix = PSMSecretString(PSMStrModelPrefix);
                if (!prefix) return nil;
                Class entityClass = PSMClassNamed([prefix stringByAppendingString:kind.capitalizedString]);
                if (record.kind || !entityClass || ![entity isKindOfClass:entityClass]) return nil;
                record.kind = kind;
            }
            if (!record.kind) return nil;
            [values addObject:record];
        }
    }
    return values;
}

static id pinProperties(void) {
    NSString *entityPID = PSMSecretString(PSMStrPinEntityPersistentID);
    NSString *entityType = PSMSecretString(PSMStrPinEntityType);
    NSString *position = PSMSecretString(PSMStrPinPosition);
    NSString *song = PSMSecretString(PSMStrRelPinSong);
    NSString *album = PSMSecretString(PSMStrRelPinAlbum);
    NSString *artist = PSMSecretString(PSMStrRelPinArtist);
    NSString *playlist = PSMSecretString(PSMStrRelPinPlaylist);
    Class propertySetClass = PSMSecretClass(PSMClsPropertySet);
    SEL initSelector = PSMSecretSelector(PSMSelInitPropertiesRelationships);
    if (!entityPID || !entityType || !position || !song || !album || !artist || !playlist ||
        !propertySetClass || !initSelector) return nil;
    NSArray *keys = @[entityPID, entityType, position];
    NSMutableDictionary *links = [NSMutableDictionary dictionary];
    for (NSString *key in @[song, album, artist, playlist]) {
        id empty = PSMCreateWithTwoObjects(propertySetClass, initSelector, "@@@", @[], @{});
        if (!empty) return nil;
        links[key] = empty;
    }
    return PSMCreateWithTwoObjects(propertySetClass, initSelector, "@@@", keys, links);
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
        Class kindClass = PSMSecretClass(PSMClsPinKind);
        Class requestClass = PSMSecretClass(PSMClsLibraryRequest);
        SEL identitySelector = PSMSecretSelector(PSMSelIdentityKind);
        SEL setKindSelector = PSMSecretSelector(PSMSelSetItemKind);
        SEL setLibrarySelector = PSMSecretSelector(PSMSelSetMediaLibrary);
        SEL setPropertiesSelector = PSMSecretSelector(PSMSelSetItemProperties);
        SEL performSelector = PSMSecretSelector(PSMSelPerformWithResponse);
        if (MPMediaLibrary.authorizationStatus != MPMediaLibraryAuthorizationStatusAuthorized ||
            !kindClass || !requestClass || !identitySelector || !setKindSelector || !setLibrarySelector ||
            !setPropertiesSelector || !performSelector) { finish(nil); return; }
        id request = [(id)requestClass new];
        if (!request || !PSMSupports((id)kindClass, identitySelector, "@") ||
            !PSMSupports(request, setKindSelector, "v@") || !PSMSupports(request, setLibrarySelector, "v@") ||
            !PSMSupports(request, setPropertiesSelector, "v@") ||
            !PSMSupports(request, performSelector, "v?")) { finish(nil); return; }
        id props = pinProperties();
        id identity = nil;
        if (!props || !PSMSendId((id)kindClass, identitySelector, &identity) || !identity) { finish(nil); return; }
        if (!PSMSendVoidId(request, setLibrarySelector, MPMediaLibrary.defaultMediaLibrary) ||
            !PSMSendVoidId(request, setKindSelector, identity) ||
            !PSMSendVoidId(request, setPropertiesSelector, props)) { finish(nil); return; }
        IMP performIMP = PSMIMP(request, performSelector);
        if (!performIMP) { finish(nil); return; }
        typedef void (*PSMPerformIMP)(id, SEL, void (^)(id, NSError *));
        PSMPerformIMP perform = PSM_CAST_IMP(PSMPerformIMP, performIMP);
        perform(request, performSelector, ^(id response, NSError *error) {
            @try {
                finish(error ? nil : pinRecords(response));
            } @catch (__unused NSException *exception) {
                finish(nil);
            }
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC),
                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ finish(nil); });
    } @catch (__unused NSException *exception) {
        finish(nil);
    }
}

BOOL PSChangeLocalPin(PSLocalPinAction action, NSString *kind, uint64_t recordID, int64_t position) {
    @try {
        if (![kinds() containsObject:kind]) return NO;
        NSString *prefix = PSMSecretString(PSMStrModelPrefix);
        if (!prefix) return NO;
        id model = modelForRecord([prefix stringByAppendingString:kind.capitalizedString], recordID);
        Class wrapperClass = PSMSecretClass(PSMClsGenericObject);
        SEL genericSelector = PSMSecretSelector(PSMSelGenericObject);
        if (!model || !wrapperClass || !genericSelector ||
            !PSMSupports((id)wrapperClass, genericSelector, "@@")) return NO;
        id entity = nil;
        if (!PSMSendIdId((id)wrapperClass, genericSelector, model, &entity) || !entity) return NO;
        Class factory = PSMSecretClass(PSMClsPinnedChangeRequest);
        if (!factory) return NO;
        id change = nil;
        switch (action) {
            case PSLocalPinActionPin: {
                SEL selector = PSMSecretSelector(PSMSelInitEntityToPin);
                if (!PSMSupports((id)factory, selector, "@@q") ||
                    !PSMSendIdIdLongLong((id)factory, selector, entity, 0, &change) || !change) return NO;
                break;
            }
            case PSLocalPinActionUnpin: {
                SEL selector = PSMSecretSelector(PSMSelInitEntityToUnPin);
                if (!PSMSupports((id)factory, selector, "@@") ||
                    !PSMSendIdId((id)factory, selector, entity, &change) || !change) return NO;
                break;
            }
            case PSLocalPinActionMove: {
                SEL selector = PSMSecretSelector(PSMSelInitEntityToMove);
                if (!PSMSupports((id)factory, selector, "@@q") ||
                    !PSMSendIdIdLongLong((id)factory, selector, entity, position, &change) || !change) return NO;
                break;
            }
        }
        return submit(change, NO);
    } @catch (__unused NSException *exception) {
        return NO;
    }
}
#endif
