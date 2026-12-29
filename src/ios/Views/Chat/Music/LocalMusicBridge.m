#import "LocalMusicBridge.h"

#if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
#import "PSMusicSecrets.h"
#include <string.h>

// Names are resolved from encrypted strings at runtime. No private symbol is
// imported, and no private class, selector or property name is stored in clear
// text in the image.

static NSNumber *favoriteFlag(MPMediaPlaylist *playlist) {
    SEL selector = PSMSecretSelector(PSMSelIsFavoriteSongsPlaylist);
    if (!selector || ![playlist respondsToSelector:selector]) {
        if (@available(iOS 17.2, *)) return nil;
        return @NO;
    }
    NSMethodSignature *sig = [playlist methodSignatureForSelector:selector];
    if (!sig || sig.numberOfArguments != 2 || strcmp(sig.methodReturnType, @encode(BOOL))) return nil;
    BOOL favorite = NO;
    if (!PSMSendBool(playlist, selector, &favorite)) return nil;
    return @(favorite);
}

MPMediaPlaylist *PSLocalFavoriteSongs(void) {
    @try {
        if (MPMediaLibrary.authorizationStatus != MPMediaLibraryAuthorizationStatusAuthorized) return nil;
        MPMediaLibrary *library = MPMediaLibrary.defaultMediaLibrary;
        SEL selector = PSMSecretSelector(PSMSelFavoriteSongsPlaylist);
        if (!selector || ![library respondsToSelector:selector]) return nil;
        NSMethodSignature *sig = [library methodSignatureForSelector:selector];
        if (!sig || sig.numberOfArguments != 2 || strcmp(sig.methodReturnType, @encode(id))) return nil;
        id value = nil;
        if (!PSMSendId(library, selector, &value)) return nil;
        if (![value isKindOfClass:MPMediaPlaylist.class] || !favoriteFlag(value).boolValue) return nil;
        return value;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static NSNumber *flag(MPMediaPlaylist *playlist, PSMKey property) {
    @try {
        NSString *key = PSMSecretString(property);
        if (!key) return nil;
        id value = [playlist valueForProperty:key];
        return [value isKindOfClass:NSNumber.class] ? value : nil;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static SEL mutation(PSLocalMusicAction action) {
    switch (action) {
        case PSLocalMusicActionRemoveSongs: return PSMSecretSelector(PSMSelDeleteItems);
        case PSLocalMusicActionKeepPlaylists: return PSMSecretSelector(PSMSelDemoteItems);
        case PSLocalMusicActionRemovePlaylist: return PSMSecretSelector(PSMSelRemovePlaylist);
    }
    return NULL;
}

static NSMethodSignature *checkedSignature(MPMediaLibrary *library, PSLocalMusicAction action) {
    SEL selector = mutation(action);
    if (!selector || ![library respondsToSelector:selector]) return nil;
    NSMethodSignature *sig = [library methodSignatureForSelector:selector];
    BOOL preserving = action == PSLocalMusicActionKeepPlaylists;
    if (!sig || sig.numberOfArguments != (preserving ? 4 : 3)) return nil;
    if (strcmp([sig getArgumentTypeAtIndex:2], @encode(id))) return nil;
    if (preserving) {
        const char *type = [sig getArgumentTypeAtIndex:3];
        if (strlen(type) != 1 || !strchr("qQlLiI", type[0])) return nil;
    }
    if (strcmp(sig.methodReturnType, @encode(BOOL)) && strcmp(sig.methodReturnType, "c") &&
        strcmp(sig.methodReturnType, @encode(void))) return nil;
    return sig;
}

BOOL PSLocalMusicAvailable(PSLocalMusicAction action) {
    @try {
        return MPMediaLibrary.authorizationStatus == MPMediaLibraryAuthorizationStatusAuthorized &&
               checkedSignature(MPMediaLibrary.defaultMediaLibrary, action) != nil;
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

static BOOL collaborationExcluded(MPMediaPlaylist *playlist) {
    NSNumber *collaborative = flag(playlist, PSMStrIsCollaborative);
    if (@available(iOS 17.3, *)) return collaborative && !collaborative.boolValue;
    return !collaborative.boolValue;
}

BOOL PSLocalRegularPlaylist(MPMediaPlaylist *playlist) {
    @try {
        NSNumber *favorite = favoriteFlag(playlist);
        if (!playlist.persistentID || !favorite || favorite.boolValue ||
            (playlist.playlistAttributes & (MPMediaPlaylistAttributeSmart | MPMediaPlaylistAttributeGenius))) return NO;
        NSNumber *folder = flag(playlist, PSMStrIsFolder);
        return folder && !folder.boolValue && collaborationExcluded(playlist);
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

BOOL PSLocalCanDeletePlaylist(MPMediaPlaylist *playlist) {
    return PSLocalRegularPlaylist(playlist) && flag(playlist, PSMStrIsDeletable).boolValue;
}

BOOL PSLocalFolder(MPMediaPlaylist *playlist) {
    return playlist.persistentID && flag(playlist, PSMStrIsFolder).boolValue;
}

BOOL PSLocalCanDeleteFolder(MPMediaPlaylist *folder) {
    return PSLocalFolder(folder) && flag(folder, PSMStrIsDeletable).boolValue &&
           collaborationExcluded(folder);
}

NSNumber *PSLocalParent(MPMediaPlaylist *playlist) {
    return flag(playlist, PSMStrParentPersistentID);
}

NSString *PSLocalCloudID(MPMediaPlaylist *playlist) {
    @try {
        NSString *key = PSMSecretString(PSMStrCloudPlaylistUniversalLibraryID);
        if (!key) return nil;
        id value = [playlist valueForProperty:key];
        return [value isKindOfClass:NSString.class] ? value : nil;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

BOOL PSLocalCanOrganize(MPMediaPlaylist *playlist) {
    return PSLocalRegularPlaylist(playlist) && flag(playlist, PSMStrIsEditable).boolValue;
}

static BOOL sameTracks(NSArray<MPMediaItem *> *items, NSArray<NSNumber *> *expected) {
    if (!items || !expected || items.count != expected.count) return NO;
    for (NSUInteger i = 0; i < items.count; ++i) {
        if (!items[i].persistentID || items[i].persistentID != expected[i].unsignedLongLongValue) return NO;
    }
    return YES;
}

BOOL PSLocalMusicSubmit(PSLocalMusicAction action, NSArray<MPMediaItem *> *songs,
                        MPMediaPlaylist *playlist, NSArray<NSNumber *> *expectedTracks) {
    @try {
        if (MPMediaLibrary.authorizationStatus != MPMediaLibraryAuthorizationStatusAuthorized) return NO;
        if (action == PSLocalMusicActionRemovePlaylist) {
            if (!playlist || !PSLocalCanDeletePlaylist(playlist) || songs.count ||
                playlist.count != expectedTracks.count || !sameTracks(playlist.items, expectedTracks)) return NO;
        } else {
            if (!songs.count || playlist || !sameTracks(songs, expectedTracks)) return NO;
            for (MPMediaItem *song in songs) {
                if (!song.persistentID || !(song.mediaType & MPMediaTypeMusic)) return NO;
            }
        }
        MPMediaLibrary *library = MPMediaLibrary.defaultMediaLibrary;
        NSMethodSignature *sig = checkedSignature(library, action);
        if (!sig) return NO;
        NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:sig];
        invocation.selector = mutation(action);
        id target = playlist ? (id)playlist : songs;
        [invocation setArgument:&target atIndex:2];
        if (action == PSLocalMusicActionKeepPlaylists) {
            uint64_t option = 0;
            [invocation setArgument:&option atIndex:3];
        }
        [invocation invokeWithTarget:library];
        if (!sig.methodReturnLength) return YES;
        BOOL accepted = NO;
        [invocation getReturnValue:&accepted];
        return accepted;
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

static SEL playlistMutation(PSLocalPlaylistAction action) {
    switch (action) {
        case PSLocalPlaylistActionRename:
        case PSLocalPlaylistActionDetails: return PSMSecretSelector(PSMSelSetValueForProperty);
        case PSLocalPlaylistActionReorder: return PSMSecretSelector(PSMSelMoveItem);
        case PSLocalPlaylistActionRemoveEntries: return PSMSecretSelector(PSMSelRemoveItems);
    }
    return NULL;
}

static BOOL returnsBool(NSMethodSignature *sig) {
    return sig && (!strcmp(sig.methodReturnType, @encode(BOOL)) || !strcmp(sig.methodReturnType, "c"));
}

BOOL PSLocalPlaylistAvailable(MPMediaPlaylist *playlist, PSLocalPlaylistAction action) {
    @try {
        if (MPMediaLibrary.authorizationStatus != MPMediaLibraryAuthorizationStatusAuthorized) return NO;
        if (!PSLocalRegularPlaylist(playlist)) return NO;
        BOOL editable = flag(playlist, PSMStrIsEditable).boolValue;
        SEL selector = playlistMutation(action);
        if (!editable || !selector || ![playlist respondsToSelector:selector]) return NO;
        NSMethodSignature *sig = [playlist methodSignatureForSelector:selector];
        if (action == PSLocalPlaylistActionRename || action == PSLocalPlaylistActionDetails) {
            return sig.numberOfArguments == 4 && returnsBool(sig) &&
                !strcmp([sig getArgumentTypeAtIndex:2], "@") && !strcmp([sig getArgumentTypeAtIndex:3], "@");
        }
        const char *type = action == PSLocalPlaylistActionReorder ? @encode(NSUInteger) : @encode(id);
        return sig.numberOfArguments == 5 && !strcmp(sig.methodReturnType, "v") &&
            !strcmp([sig getArgumentTypeAtIndex:2], type) && !strcmp([sig getArgumentTypeAtIndex:3], type) &&
            !strcmp([sig getArgumentTypeAtIndex:4], "@?");
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

BOOL PSLocalPlaylistSubmit(MPMediaPlaylist *playlist, PSLocalPlaylistAction action,
                           NSString *text, NSIndexSet *positions, NSUInteger destination,
                           NSArray<NSNumber *> *expectedTracks) {
    @try {
        if (!PSLocalPlaylistAvailable(playlist, action)) return NO;
        NSArray<MPMediaItem *> *items = playlist.items;
        if (playlist.count != items.count || !sameTracks(items, expectedTracks)) return NO;
        SEL selector = playlistMutation(action);
        NSInvocation *call = [NSInvocation invocationWithMethodSignature:[playlist methodSignatureForSelector:selector]];
        call.selector = selector;
        if (action == PSLocalPlaylistActionRename || action == PSLocalPlaylistActionDetails) {
            NSString *property = action == PSLocalPlaylistActionRename ? MPMediaPlaylistPropertyName : MPMediaPlaylistPropertyDescriptionText;
            [call setArgument:&text atIndex:2];
            [call setArgument:&property atIndex:3];
            [call invokeWithTarget:playlist];
            BOOL accepted = NO;
            [call getReturnValue:&accepted];
            return accepted;
        }
        if (!positions.count || positions.lastIndex >= items.count) return NO;
        void (^completion)(void) = ^{};
        [call setArgument:&completion atIndex:4];
        if (action == PSLocalPlaylistActionReorder) {
            NSUInteger source = positions.firstIndex;
            if (positions.count != 1 || destination >= items.count || source == destination) return NO;
            [call setArgument:&source atIndex:2];
            [call setArgument:&destination atIndex:3];
            [call invokeWithTarget:playlist];
        } else {
            NSArray *removed = [items objectsAtIndexes:positions];
            [call setArgument:&removed atIndex:2];
            [call setArgument:&positions atIndex:3];
            [call invokeWithTarget:playlist];
        }
        return YES;
    } @catch (__unused NSException *exception) {
        return NO;
    }
}
#endif
