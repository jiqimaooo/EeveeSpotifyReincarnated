#import <UIKit/UIKit.h>
#import "EeveeEqualizer.h"
#import "EeveeSpeedPitch.h"

NS_ASSUME_NONNULL_BEGIN

void EeveeSBInvokeSeekDouble(id target, SEL selector, double argument);
void EeveeSBInvokeSeekInteger(id target, SEL selector, long long argument);
BOOL EeveeInvokeSeekEsperanto(id target, double positionSeconds);
BOOL EeveeInvokeSkipEsperanto(id target, BOOL nextTrack);
BOOL EeveeInvokeSkipToTrackEsperanto(id target, id track);
BOOL EeveeInvokeSetPausedEsperanto(id target, BOOL paused);
BOOL EeveeInvokeSetShufflingEsperanto(id target,
                                      BOOL shuffling,
                                      BOOL clearSmartShuffleMode,
                                      void (^ _Nullable completion)(BOOL ok, NSString * _Nullable errorDesc));
BOOL EeveeInvokeSetRepeatEsperanto(id target,
                                   NSInteger repeatMode,
                                   BOOL allowContext,
                                   BOOL allowTrack,
                                   void (^ _Nullable completion)(BOOL ok, NSString * _Nullable errorDesc));
BOOL EeveeFetchQueueEsperanto(id target, void (^completion)(id _Nullable queue));
BOOL EeveeInvokeOpenNativeNowPlaying(id manager);
BOOL EeveeInvokeOpenInternalURI(id dispatcher, NSURL *url);
void EeveeInvokeBoolCompletionBlock(id _Nullable block, BOOL value);
BOOL EeveeCollectionCanMutateSavedState(void);
BOOL EeveeCollectionSetTrackSaved(NSString *uri, BOOL saved, void (^ _Nullable completion)(BOOL ok));
NSString *EeveeJBRootPath(NSString *path);
BOOL EeveeSetMainInfoValue(NSString *key, id value);
UIImage *_Nullable EeveeRenderTemplate(UIView *view);
UIImage *_Nullable EeveeEncoreIconImage(UIView *iconView, BOOL active);
BOOL EeveeFireTap(UIView *root);
int EeveeInstallColorSwaps(BOOL amoled, NSInteger accentRGB);
void EeveeColorSwapStats(long *grey, long *green, long *uiColor);
BOOL EeveePinSetter(id object, SEL setter, id value);
BOOL EeveeInterceptBackground(UIView *view, void (^sink)(UIColor *color));
void EeveeInstallTabBarLaunchHooks(void (^onWindow)(UIView *stock),
                                   void (^onSubview)(UIView *stock, UIView *subview),
                                   void (^onCompactLayout)(UIView *compactView));
void EeveeInstallNowPlayingBarAppearHook(void (^onWillAppear)(UIViewController *container));
void EeveeInstallStatusBannerHook(void (^onLayout)(UIView *banner));

// Adaptive System Light / Dark Theme Engine (0 = System, 1 = Light, 2 = Dark)
void EeveeInstallAdaptiveTheme(NSInteger mode);
void EeveeSetAppearanceMode(NSInteger mode, BOOL animated);
NSInteger EeveeGetAppearanceMode(void);
BOOL EeveeIsLightThemeActive(void);
NSInteger EeveeTargetInterfaceStyleRaw(void);
uint64_t EeveeCurrentThemeGeneration(void);
void EeveeMarkGlassOwnView(UIView *view);
void EeveeApplyThemeToSubtree(UIView *view);
void EeveeSetLiquidGlassTabBarActive(BOOL active);
void EeveeSetLiquidGlassNowPlayingBarActive(BOOL active);

// Artist-page download button of the Pixie companion. They resolve its exported functions at
// runtime and do nothing when the companion is not loaded.
void EeveePixieUpdateArtistDownloads(UIView *header, UIButton *_Nullable externalButton);
NSString *_Nullable EeveePixieArtistURIForHeader(UIView *header);
void EeveePixieInstallArtistFollow(void);
// The Pixie download manager page in Eevee's settings list. Both do nothing when the companion is not loaded.
BOOL EeveePixieDownloadsAvailable(void);
NSString *EeveePixieStartupSummary(void);
UIViewController *_Nullable EeveePixieMakeDownloadsController(void);
void EeveePixieFetchLyricsMetadata(NSString *trackURI, void (^completion)(NSDictionary *_Nullable metadata));
dispatch_block_t _Nullable EeveePixieReadDownloadedTrackURIs(void (^completion)(NSArray<NSString *> *_Nullable tracks));
void EeveePixieObserveDownloadCompletion(BOOL enabled);
NSInteger EeveePixieArtistFollowing(UIView *header, void (^changed)(void));
// 1 saved, 0 not saved, -1 not known yet. `changed` runs when Spotify reports a new state.
NSInteger EeveePixieSavedState(UIView *page, NSString *uri, void (^changed)(void));

NS_ASSUME_NONNULL_END
