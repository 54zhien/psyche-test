#pragma once

#if PSYCHE_LOCAL_MUSIC && !DEBUG
#error Local music controls require an explicitly opted-in Debug build.
#endif
#if PSYCHE_TESTFLIGHT_MUSIC && DEBUG
#error TestFlight music requires a Release candidate.
#endif

#if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
#import <MediaPlayer/MediaPlayer.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, PSLocalMusicAction) {
    PSLocalMusicActionRemoveSongs,
    PSLocalMusicActionKeepPlaylists,
    PSLocalMusicActionRemovePlaylist,
};

FOUNDATION_EXPORT BOOL PSLocalMusicAvailable(PSLocalMusicAction action);
FOUNDATION_EXPORT BOOL PSLocalRegularPlaylist(MPMediaPlaylist *playlist);
FOUNDATION_EXPORT MPMediaPlaylist * _Nullable PSLocalFavoriteSongs(void);
FOUNDATION_EXPORT BOOL PSLocalCanDeletePlaylist(MPMediaPlaylist *playlist);
FOUNDATION_EXPORT BOOL PSLocalMusicSubmit(PSLocalMusicAction action, NSArray<MPMediaItem *> *songs,
                                          MPMediaPlaylist * _Nullable playlist, NSArray<NSNumber *> *expectedTracks);

typedef NS_ENUM(NSInteger, PSLocalPlaylistAction) {
    PSLocalPlaylistActionRename,
    PSLocalPlaylistActionDetails,
    PSLocalPlaylistActionReorder,
    PSLocalPlaylistActionRemoveEntries,
};

FOUNDATION_EXPORT BOOL PSLocalPlaylistAvailable(MPMediaPlaylist *playlist, PSLocalPlaylistAction action);
FOUNDATION_EXPORT BOOL PSLocalPlaylistSubmit(MPMediaPlaylist *playlist, PSLocalPlaylistAction action,
                                             NSString *text, NSIndexSet *positions, NSUInteger destination,
                                             NSArray<NSNumber *> *expectedTracks);

FOUNDATION_EXPORT BOOL PSLocalFolder(MPMediaPlaylist *playlist);
FOUNDATION_EXPORT BOOL PSLocalCanDeleteFolder(MPMediaPlaylist *folder);
FOUNDATION_EXPORT NSNumber * _Nullable PSLocalParent(MPMediaPlaylist *playlist);
FOUNDATION_EXPORT NSString * _Nullable PSLocalCloudID(MPMediaPlaylist *playlist);
FOUNDATION_EXPORT BOOL PSLocalDeleteFolder(MPMediaPlaylist *folder);
FOUNDATION_EXPORT BOOL PSLocalMovePlaylist(MPMediaPlaylist *playlist, MPMediaPlaylist *folder);
FOUNDATION_EXPORT BOOL PSLocalSetCover(MPMediaPlaylist *playlist, UIImage *image);
FOUNDATION_EXPORT BOOL PSLocalCanOrganize(MPMediaPlaylist *playlist);
FOUNDATION_EXPORT BOOL PSLocalModelBusy(void);

typedef NS_ENUM(NSInteger, PSLocalLibraryRule) {
    PSLocalLibraryRulePlaylist,
    PSLocalLibraryRuleFavorite,
};

FOUNDATION_EXPORT NSNumber * _Nullable PSLocalReadRule(PSLocalLibraryRule rule);
FOUNDATION_EXPORT BOOL PSLocalCanChangeRule(PSLocalLibraryRule rule);

@interface PSLocalRuleWrite : NSObject
@property (atomic, readonly, nullable, copy) NSNumber *succeeded;
@end

FOUNDATION_EXPORT PSLocalRuleWrite * _Nullable PSLocalChangeRule(PSLocalLibraryRule rule, int64_t expected, int64_t desired);
FOUNDATION_EXPORT NSString * _Nullable PSLocalMusicDatabaseID(void);
FOUNDATION_EXPORT NSString * _Nullable PSLocalMusicCapabilities(void);

typedef NS_ENUM(NSInteger, PSLocalPinAction) {
    PSLocalPinActionPin,
    PSLocalPinActionUnpin,
    PSLocalPinActionMove
};

@interface PSLocalPin : NSObject
@property (nonatomic, readonly) uint64_t recordID;
@property (nonatomic, readonly) int64_t position;
@property (nonatomic, readonly) NSString *kind;
@end

FOUNDATION_EXPORT void PSReadLocalPins(void (^completion)(NSArray<PSLocalPin *> * _Nullable));
FOUNDATION_EXPORT BOOL PSChangeLocalPin(PSLocalPinAction action, NSString *kind, uint64_t recordID, int64_t position);

NS_ASSUME_NONNULL_END
#endif
