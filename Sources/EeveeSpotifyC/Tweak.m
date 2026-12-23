#import <Orion/Orion.h>
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import "Tweak.h"

#if THEOS_PACKAGE_SCHEME_ROOTHIDE
#import <roothide.h>
#else
#import <libroot.h>
#endif

NSString *EeveeJBRootPath(NSString *path) {
#if THEOS_PACKAGE_SCHEME_ROOTHIDE
    return jbroot(path);
#else
    return JBROOT_PATH_NSSTRING(path);
#endif
}

void EeveeSBInvokeSeekDouble(id target, SEL selector, double argument) {
    if (!target || !selector) return;
    typedef id (*SeekFn)(id, SEL, double);
    SeekFn fn = (SeekFn)objc_msgSend;
    (void)fn(target, selector, argument);
}

void EeveeSBInvokeSeekInteger(id target, SEL selector, long long argument) {
    if (!target || !selector) return;
    typedef id (*SeekIntFn)(id, SEL, long long);
    SeekIntFn fn = (SeekIntFn)objc_msgSend;
    (void)fn(target, selector, argument);
}

BOOL EeveeInvokeSeekEsperanto(id target, double positionSeconds) {
    if (!target) return NO;
    // Verified on Spotify 9.2.6: -[SPTEsperantoPlayer seekTo:] forwards to
    // seekTo:relative:options:creatorTimestampPositionMs: with relative=0, options=nil, creator=-1.0.
    SEL singleSel = NSSelectorFromString(@"seekTo:");
    if ([target respondsToSelector:singleSel]) {
        typedef id (*Seek1Fn)(id, SEL, double);
        Seek1Fn fn = (Seek1Fn)objc_msgSend;
        (void)fn(target, singleSel, positionSeconds);
        return YES;
    }
    SEL fourSel = NSSelectorFromString(@"seekTo:relative:options:creatorTimestampPositionMs:");
    if ([target respondsToSelector:fourSel]) {
        typedef id (*Seek4Fn)(id, SEL, double, long long, id, double);
        Seek4Fn fn = (Seek4Fn)objc_msgSend;
        // creatorTimestampPositionMs MUST be -1.0 (unset); passing 0.0 seeks to 0:00!
        (void)fn(target, fourSel, positionSeconds, 0, nil, -1.0);
        return YES;
    }
    return NO;
}

BOOL EeveeInvokeSkipEsperanto(id target, BOOL nextTrack) {
    if (!target) return NO;
    SEL sel = NSSelectorFromString(
        nextTrack
            ? @"skipToNextTrackWithOptions:track:loggingParams:"
            : @"skipToPreviousTrackWithOptions:track:loggingParams:"
    );
    if (![target respondsToSelector:sel]) return NO;
    typedef id (*Skip3Fn)(id, SEL, id, id, id);
    Skip3Fn fn = (Skip3Fn)objc_msgSend;
    (void)fn(target, sel, nil, nil, nil);
    return YES;
}

BOOL EeveeInvokeSkipToTrackEsperanto(id target, id track) {
    if (!target || !track) return NO;
    // Verified on Spotify 9.2.6: -[SPTEsperantoPlayer skipToNextTrackWithOptions:track:loggingParams:] (@40@0:8@16@24@32)
    SEL sel = NSSelectorFromString(@"skipToNextTrackWithOptions:track:loggingParams:");
    if ([target respondsToSelector:sel]) {
        typedef id (*Skip3Fn)(id, SEL, id, id, id);
        Skip3Fn fn = (Skip3Fn)objc_msgSend;
        (void)fn(target, sel, nil, track, nil);
        return YES;
    }
    SEL sel2 = NSSelectorFromString(@"skipToNextTrackWithOptions:track:");
    if ([target respondsToSelector:sel2]) {
        typedef id (*Skip2Fn)(id, SEL, id, id);
        Skip2Fn fn = (Skip2Fn)objc_msgSend;
        (void)fn(target, sel2, nil, track);
        return YES;
    }
    return NO;
}

BOOL EeveeInvokeSetPausedEsperanto(id target, BOOL paused) {
    if (!target) return NO;
    // Verified on Spotify 9.2.6: SPTEsperantoPlayer exports pause: and resume: (@24@0:8@16).
    SEL sel = NSSelectorFromString(paused ? @"pause:" : @"resume:");
    if (![target respondsToSelector:sel]) return NO;
    typedef id (*PauseFn)(id, SEL, id);
    PauseFn fn = (PauseFn)objc_msgSend;
    (void)fn(target, sel, nil);
    return YES;
}

BOOL EeveeInvokeSetShufflingEsperanto(id target, BOOL shuffling) {
    if (!target) return NO;
    // Verified on Spotify 9.2.6: -[SPTEsperantoPlayer setShufflingContext:] (@20@0:8B16).
    SEL sel = NSSelectorFromString(@"setShufflingContext:");
    if (![target respondsToSelector:sel]) return NO;
    typedef id (*ShuffleFn)(id, SEL, BOOL);
    ShuffleFn fn = (ShuffleFn)objc_msgSend;
    (void)fn(target, sel, shuffling);
    return YES;
}

BOOL EeveeInvokeSetRepeatEsperanto(id target, NSInteger repeatMode) {
    if (!target) return NO;
    // repeatMode: 0 = off, 1 = context, 2 = track
    // Verified on Spotify 9.2.6: setRepeatingContext: / setRepeatingTrack: take raw BOOL (@20@0:8B16).
    // Do NOT pass SPTPlayerOptions to setOptions: (it expects SPTPlayerOptionOverrides with NSNumber* properties).
    SEL ctxSel = NSSelectorFromString(@"setRepeatingContext:");
    SEL trkSel = NSSelectorFromString(@"setRepeatingTrack:");
    if (![target respondsToSelector:ctxSel] && ![target respondsToSelector:trkSel]) {
        return NO;
    }
    typedef id (*RepeatFn)(id, SEL, BOOL);
    RepeatFn fn = (RepeatFn)objc_msgSend;
    if (repeatMode == 2) {
        if ([target respondsToSelector:ctxSel]) (void)fn(target, ctxSel, YES);
        if ([target respondsToSelector:trkSel]) (void)fn(target, trkSel, YES);
    } else if (repeatMode == 1) {
        if ([target respondsToSelector:trkSel]) (void)fn(target, trkSel, NO);
        if ([target respondsToSelector:ctxSel]) (void)fn(target, ctxSel, YES);
    } else {
        if ([target respondsToSelector:trkSel]) (void)fn(target, trkSel, NO);
        if ([target respondsToSelector:ctxSel]) (void)fn(target, ctxSel, NO);
    }
    return YES;
}

static id EeveeMakeNavigationReason(void) {
    Class reasonClass = NSClassFromString(@"SPTUBINavigationReason");
    if (!reasonClass) return nil;
    SEL passSel = NSSelectorFromString(@"passthrough");
    if ([reasonClass respondsToSelector:passSel]) {
        typedef id (*ClsFn)(Class, SEL);
        id r = ((ClsFn)objc_msgSend)(reasonClass, passSel);
        if (r) return r;
    }
    SEL unkSel = NSSelectorFromString(@"unknown");
    if ([reasonClass respondsToSelector:unkSel]) {
        typedef id (*ClsFn)(Class, SEL);
        id r = ((ClsFn)objc_msgSend)(reasonClass, unkSel);
        if (r) return r;
    }
    SEL initSel = NSSelectorFromString(@"initWithSourceApplication:interactionID:");
    if ([reasonClass instancesRespondToSelector:initSel]) {
        typedef id (*InitFn)(id, SEL, id, id);
        return ((InitFn)objc_msgSend)([reasonClass alloc], initSel, nil, nil);
    }
    return nil;
}

BOOL EeveeFetchQueueEsperanto(id target, void (^completion)(id _Nullable queue)) {
    if (!target || !completion) return NO;
    // Verified on Spotify 9.2.6:
    // -[SPTEsperantoPlayer fetchQueue:on:] -> v32@0:8@?<v@?@"<SPTPlayerQueue>">16@"OS_dispatch_queue"24
    SEL fetchQueueSel = NSSelectorFromString(@"fetchQueue:on:");
    if ([target respondsToSelector:fetchQueueSel]) {
        typedef void (*FetchQueueFn)(id, SEL, void (^)(id), dispatch_queue_t);
        void (^cb)(id) = ^(id queue) {
            completion(queue);
        };
        ((FetchQueueFn)objc_msgSend)(target, fetchQueueSel, cb, dispatch_get_main_queue());
        return YES;
    }
    // Fallback verified on Spotify 9.2.6:
    // -[SPTEsperantoPlayer fetchState:reverseCap:futureCap:on:] -> v48@0:8@?<v@?@"SPTPlayerState">16Q24Q32@"OS_dispatch_queue"40
    SEL fetchStateSel = NSSelectorFromString(@"fetchState:reverseCap:futureCap:on:");
    if ([target respondsToSelector:fetchStateSel]) {
        typedef void (*FetchStateFn)(id, SEL, void (^)(id), NSUInteger, NSUInteger, dispatch_queue_t);
        void (^cb)(id) = ^(id state) {
            completion(state);
        };
        ((FetchStateFn)objc_msgSend)(target, fetchStateSel, cb, 2, 100, dispatch_get_main_queue());
        return YES;
    }
    return NO;
}

BOOL EeveeInvokeOpenNativeNowPlaying(id manager) {
    if (!manager) return NO;
    id reason = EeveeMakeNavigationReason();
    if (!reason) return NO;
    // Verified on Spotify 9.2.6:
    // - setNowPlayingUIVisibleWithNavigationReason:completion: (v32@0:8@"SPTUBINavigationReason"16@?<v@?>24)
    // - setExpandedUIVisibility:navigationReason:completion:    (v40@0:8q16@"SPTUBINavigationReason"24@?<v@?>32)
    //   where visibility 0 = visible/expanded, 1 = hidden/dismissed; must run on main thread.
    SEL showSel = NSSelectorFromString(@"setNowPlayingUIVisibleWithNavigationReason:completion:");
    SEL expandSel = NSSelectorFromString(@"setExpandedUIVisibility:navigationReason:completion:");
    BOOL canShow = [manager respondsToSelector:showSel];
    BOOL canExpand = [manager respondsToSelector:expandSel];
    if (!canShow && !canExpand) return NO;

    dispatch_block_t invoke = ^{
        @try {
            if (canShow) {
                typedef void (*ShowFn)(id, SEL, id, void (^)(void));
                ((ShowFn)objc_msgSend)(manager, showSel, reason, nil);
            } else if (canExpand) {
                typedef void (*ExpandFn)(id, SEL, long long, id, void (^)(void));
                ((ExpandFn)objc_msgSend)(manager, expandSel, 0, reason, nil);
            }
        } @catch (NSException *e) {
            (void)e;
        }
    };
    if ([NSThread isMainThread]) {
        invoke();
    } else {
        dispatch_async(dispatch_get_main_queue(), invoke);
    }
    return YES;
}

BOOL EeveeInvokeOpenInternalURI(id dispatcher, NSURL *url) {
    if (!dispatcher || !url) return NO;
    SEL shortSel = NSSelectorFromString(@"navigateToURI:options:interactionID:");
    SEL fullSel = NSSelectorFromString(@"navigateToURI:options:reason:completionHandler:resultHandler:");
    BOOL hasShort = [dispatcher respondsToSelector:shortSel];
    BOOL hasFull = [dispatcher respondsToSelector:fullSel];
    if (!hasShort && !hasFull) return NO;

    id reason = hasFull ? EeveeMakeNavigationReason() : nil;
    if (!hasShort && !reason) return NO;

    dispatch_block_t invoke = ^{
        @try {
            if (hasShort) {
                typedef void (*NavShortFn)(id, SEL, NSURL *, long long, id);
                ((NavShortFn)objc_msgSend)(dispatcher, shortSel, url, 0, nil);
            } else if (hasFull) {
                typedef void (*NavFullFn)(id, SEL, NSURL *, long long, id, id, id);
                ((NavFullFn)objc_msgSend)(dispatcher, fullSel, url, 0, reason, nil, nil);
            }
        } @catch (NSException *e) {
            (void)e;
        }
    };
    if ([NSThread isMainThread]) {
        invoke();
    } else {
        dispatch_async(dispatch_get_main_queue(), invoke);
    }
    return YES;
}

void EeveeInvokeBoolCompletionBlock(id _Nullable block, BOOL value) {
    if (!block) return;
    @try {
        void (^typed)(BOOL) = (void (^)(BOOL))block;
        typed(value);
    } @catch (NSException *e) {
        (void)e;
    }
}

BOOL EeveeSetMainInfoValue(NSString *key, id value) {
    @try {
        id info = (__bridge id)CFBundleGetInfoDictionary(CFBundleGetMainBundle());
        if (![info isKindOfClass:NSMutableDictionary.class]) return NO;
        [(NSMutableDictionary *)info setObject:value forKey:key];
        return [[NSBundle.mainBundle objectForInfoDictionaryKey:key] isEqual:value];
    } @catch (NSException *e) {
        return NO;
    }
}

static void writeDebugLog(NSString *message) {
    NSString *logPath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"eeveespotify_debug.log"];
    NSString *timestamp = [[NSDate date] description];
    NSString *logMessage = [NSString stringWithFormat:@"[%@] %@\n", timestamp, message];

    if ([[NSFileManager defaultManager] fileExistsAtPath:logPath]) {
        NSFileHandle *fileHandle = [NSFileHandle fileHandleForWritingAtPath:logPath];
        [fileHandle seekToEndOfFile];
        [fileHandle writeData:[logMessage dataUsingEncoding:NSUTF8StringEncoding]];
        [fileHandle closeFile];
    } else {
        [logMessage writeToFile:logPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
}

__attribute__((constructor)) static void init() {
    @try {
        NSLog(@"[EeveeSpotify] Initializing tweak...");

        // Initialize Orion - do not remove this line.
        orion_init();

        NSLog(@"[EeveeSpotify] Tweak initialized successfully");
        // Custom initialization code goes here.
    }
    @catch (NSException *exception) {
        NSString *errorMsg = [NSString stringWithFormat:@"ERROR: Failed to initialize tweak: %@, Reason: %@", exception, [exception reason]];
        NSLog(@"[EeveeSpotify] %@", errorMsg);
        writeDebugLog(errorMsg);
    }
}
