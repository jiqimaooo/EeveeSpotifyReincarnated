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

static void EeveeAttachSPTaskCompletion(id _Nullable task,
                                        void (^ _Nullable completion)(BOOL ok, NSString * _Nullable errorDesc)) {
    if (!completion) return;
    if (!task) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(NO, @"nil_task");
        });
        return;
    }
    // Verified on Spotify 9.2.6:
    // -[SPTask addCallback:on:]      (@32@0:8@?16@24, block: void (^)(id value))
    // -[SPTask addErrorCallback:on:] (@32@0:8@?16@24, block: void (^)(NSError *error))
    SEL okSel = NSSelectorFromString(@"addCallback:on:");
    SEL errSel = NSSelectorFromString(@"addErrorCallback:on:");
    BOOL hasOk = [task respondsToSelector:okSel];
    BOOL hasErr = [task respondsToSelector:errSel];
    if (!hasOk && !hasErr) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(YES, nil);
        });
        return;
    }

    __block BOOL finished = NO;
    void (^finish)(BOOL, NSString *) = ^(BOOL ok, NSString *errDesc) {
        if (finished) return;
        finished = YES;
        completion(ok, errDesc);
    };

    typedef id (*TaskHookFn)(id, SEL, void (^)(id), dispatch_queue_t);
    TaskHookFn hookFn = (TaskHookFn)objc_msgSend;
    @try {
        if (hasOk) {
            void (^okBlock)(id) = ^(id value) {
                (void)value;
                finish(YES, nil);
            };
            (void)hookFn(task, okSel, okBlock, dispatch_get_main_queue());
        }
        if (hasErr) {
            void (^errBlock)(id) = ^(id errObj) {
                NSString *desc = [errObj respondsToSelector:@selector(localizedDescription)]
                    ? [errObj localizedDescription]
                    : [errObj description];
                finish(NO, desc ?: @"player_error");
            };
            (void)hookFn(task, errSel, errBlock, dispatch_get_main_queue());
        }
    } @catch (NSException *e) {
        NSString *reason = e.reason ?: @"exception";
        dispatch_async(dispatch_get_main_queue(), ^{
            finish(NO, reason);
        });
    }
}

static id _Nullable EeveeInvokeSetOptionsOverrides(id target, id overrides) {
    if (!target || !overrides) return nil;
    // Verified on Spotify 9.2.6:
    // -[SPTEsperantoPlayer setOptions:] (@24@0:8@16) accepts SPTPlayerOptionOverrides *.
    SEL setOptionsSel = NSSelectorFromString(@"setOptions:");
    if ([target respondsToSelector:setOptionsSel]) {
        typedef id (*SetOptionsFn)(id, SEL, id);
        return ((SetOptionsFn)objc_msgSend)(target, setOptionsSel, overrides);
    }
    SEL setOptionsLogSel = NSSelectorFromString(@"setOptions:loggingParams:");
    if ([target respondsToSelector:setOptionsLogSel]) {
        typedef id (*SetOptionsLogFn)(id, SEL, id, id);
        return ((SetOptionsLogFn)objc_msgSend)(target, setOptionsLogSel, overrides, nil);
    }
    return nil;
}

static id _Nullable EeveeCreateOptionOverrides(NSNumber * _Nullable shuffling,
                                               NSNumber * _Nullable repeatingContext,
                                               NSNumber * _Nullable repeatingTrack,
                                               NSDictionary * _Nullable modes) {
    Class overridesClass = NSClassFromString(@"SPTPlayerOptionOverrides");
    if (!overridesClass) return nil;
    // Verified on Spotify 9.2.6: all setters on SPTPlayerOptionOverrides take object args (v24@0:8@16).
    id overrides = [[overridesClass alloc] init];
    if (!overrides) return nil;
    typedef void (*SetObjFn)(id, SEL, id);
    SetObjFn setObj = (SetObjFn)objc_msgSend;

    if (shuffling != nil) {
        SEL sel = NSSelectorFromString(@"setShufflingContext:");
        if ([overrides respondsToSelector:sel]) setObj(overrides, sel, shuffling);
    }
    if (repeatingContext != nil) {
        SEL sel = NSSelectorFromString(@"setRepeatingContext:");
        if ([overrides respondsToSelector:sel]) setObj(overrides, sel, repeatingContext);
    }
    if (repeatingTrack != nil) {
        SEL sel = NSSelectorFromString(@"setRepeatingTrack:");
        if ([overrides respondsToSelector:sel]) setObj(overrides, sel, repeatingTrack);
    }
    if (modes != nil) {
        SEL sel = NSSelectorFromString(@"setModes:");
        if ([overrides respondsToSelector:sel]) setObj(overrides, sel, modes);
    }
    return overrides;
}

BOOL EeveeInvokeSetShufflingEsperanto(id target,
                                      BOOL shuffling,
                                      BOOL clearSmartShuffleMode,
                                      void (^ _Nullable completion)(BOOL ok, NSString * _Nullable errorDesc)) {
    if (!target) return NO;
    SEL directSel = NSSelectorFromString(@"setShufflingContext:");
    BOOL canDirect = [target respondsToSelector:directSel];
    SEL setOptionsSel = NSSelectorFromString(@"setOptions:");
    BOOL canOverrides = [target respondsToSelector:setOptionsSel] && (NSClassFromString(@"SPTPlayerOptionOverrides") != nil);

    if (!canDirect && !canOverrides) return NO;

    @try {
        // When clearing Smart Shuffle enhancement mode or preferring atomic option overrides,
        // submit SPTPlayerOptionOverrides via setOptions: (matching Spotify 9.2.6 native behavior),
        // with automatic fallback to direct setShufflingContext: if setting modes is rejected.
        if (canOverrides && clearSmartShuffleMode) {
            NSDictionary *modes = @{ @"context_enhancement": @"NONE" };
            id overrides = EeveeCreateOptionOverrides(@(shuffling), nil, nil, modes);
            id task = EeveeInvokeSetOptionsOverrides(target, overrides);
            if (task) {
                EeveeAttachSPTaskCompletion(task, ^(BOOL ok, NSString * _Nullable errorDesc) {
                    if (ok || !canDirect) {
                        if (completion) completion(ok, errorDesc);
                        return;
                    }
                    // Retry without modes in case the current context disallows setting modes.
                    typedef id (*ShuffleFn)(id, SEL, BOOL);
                    id fallbackTask = ((ShuffleFn)objc_msgSend)(target, directSel, shuffling);
                    EeveeAttachSPTaskCompletion(fallbackTask, completion);
                });
                return YES;
            }
        }

        if (canDirect) {
            // Verified on Spotify 9.2.6: -[SPTEsperantoPlayer setShufflingContext:] (@20@0:8B16).
            typedef id (*ShuffleFn)(id, SEL, BOOL);
            id task = ((ShuffleFn)objc_msgSend)(target, directSel, shuffling);
            if (task) {
                EeveeAttachSPTaskCompletion(task, ^(BOOL ok, NSString * _Nullable errorDesc) {
                    if (ok || !canOverrides) {
                        if (completion) completion(ok, errorDesc);
                        return;
                    }
                    id overrides = EeveeCreateOptionOverrides(@(shuffling), nil, nil, nil);
                    id retryTask = EeveeInvokeSetOptionsOverrides(target, overrides);
                    EeveeAttachSPTaskCompletion(retryTask, completion);
                });
                return YES;
            }
        }

        if (canOverrides) {
            id overrides = EeveeCreateOptionOverrides(@(shuffling), nil, nil, nil);
            id task = EeveeInvokeSetOptionsOverrides(target, overrides);
            if (task) {
                EeveeAttachSPTaskCompletion(task, completion);
                return YES;
            }
        }
    } @catch (NSException *e) {
        if (completion) {
            NSString *reason = e.reason ?: @"exception";
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO, reason);
            });
        }
        return NO;
    }
    return NO;
}

BOOL EeveeInvokeSetRepeatEsperanto(id target,
                                   NSInteger repeatMode,
                                   BOOL allowContext,
                                   BOOL allowTrack,
                                   void (^ _Nullable completion)(BOOL ok, NSString * _Nullable errorDesc)) {
    if (!target) return NO;
    // repeatMode: 0 = off, 1 = context, 2 = track
    // Verified on Spotify 9.2.6 native repeat handler:
    // Spotify constructs SPTPlayerOptionOverrides (NSNumber * properties) and calls -[SPTEsperantoPlayer setOptions:]
    // atomically, omitting repeatingContext when disallowTogglingRepeatContext is active.
    NSNumber *ctxVal = nil;
    NSNumber *trkVal = nil;
    if (repeatMode == 2) {
        trkVal = @YES;
        if (allowContext) {
            ctxVal = @YES;
        }
    } else if (repeatMode == 1) {
        ctxVal = @YES;
        if (allowTrack) {
            trkVal = @NO;
        }
    } else {
        if (allowTrack || !allowContext) {
            trkVal = @NO;
        }
        if (allowContext || !allowTrack) {
            ctxVal = @NO;
        }
    }

    SEL ctxSel = NSSelectorFromString(@"setRepeatingContext:");
    SEL trkSel = NSSelectorFromString(@"setRepeatingTrack:");
    BOOL canCtx = [target respondsToSelector:ctxSel];
    BOOL canTrk = [target respondsToSelector:trkSel];
    SEL setOptionsSel = NSSelectorFromString(@"setOptions:");
    BOOL canOverrides = [target respondsToSelector:setOptionsSel] && (NSClassFromString(@"SPTPlayerOptionOverrides") != nil);

    if (!canOverrides && !canCtx && !canTrk) {
        return NO;
    }

    @try {
        if (canOverrides) {
            id overrides = EeveeCreateOptionOverrides(nil, ctxVal, trkVal, nil);
            id task = EeveeInvokeSetOptionsOverrides(target, overrides);
            if (task) {
                EeveeAttachSPTaskCompletion(task, ^(BOOL ok, NSString * _Nullable errorDesc) {
                    if (ok) {
                        if (completion) completion(YES, nil);
                        return;
                    }
                    // Fallback: if atomic setOptions: failed (for example, context rejected one field),
                    // try the single primary setter directly.
                    typedef id (*RepeatFn)(id, SEL, BOOL);
                    RepeatFn fn = (RepeatFn)objc_msgSend;
                    id fallbackTask = nil;
                    if (repeatMode == 2 && canTrk) {
                        fallbackTask = fn(target, trkSel, YES);
                    } else if (repeatMode == 1 && canCtx) {
                        fallbackTask = fn(target, ctxSel, YES);
                    } else if (repeatMode == 0) {
                        if (canTrk && allowTrack) {
                            fallbackTask = fn(target, trkSel, NO);
                        }
                        if (canCtx && allowContext) {
                            fallbackTask = fn(target, ctxSel, NO);
                        }
                    }
                    if (fallbackTask) {
                        EeveeAttachSPTaskCompletion(fallbackTask, completion);
                    } else if (completion) {
                        completion(NO, errorDesc);
                    }
                });
                return YES;
            }
        }

        // Direct Esperanto setters fallback (@20@0:8B16).
        typedef id (*RepeatFn)(id, SEL, BOOL);
        RepeatFn fn = (RepeatFn)objc_msgSend;
        id lastTask = nil;
        if (repeatMode == 2) {
            if (allowContext && canCtx) lastTask = fn(target, ctxSel, YES);
            if (canTrk) lastTask = fn(target, trkSel, YES);
        } else if (repeatMode == 1) {
            if (allowTrack && canTrk) lastTask = fn(target, trkSel, NO);
            if (canCtx) lastTask = fn(target, ctxSel, YES);
        } else {
            if (canTrk && (allowTrack || !allowContext)) lastTask = fn(target, trkSel, NO);
            if (canCtx && (allowContext || !allowTrack)) lastTask = fn(target, ctxSel, NO);
        }
        if (lastTask) {
            EeveeAttachSPTaskCompletion(lastTask, completion);
            return YES;
        }
    } @catch (NSException *e) {
        if (completion) {
            NSString *reason = e.reason ?: @"exception";
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO, reason);
            });
        }
        return NO;
    }
    return NO;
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
