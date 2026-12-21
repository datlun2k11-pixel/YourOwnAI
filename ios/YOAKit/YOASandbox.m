//
//  YOASandbox.m
//  YourOwnAI
//
//  Boots the embedded iSH ARM64 guest and exposes shell execution.
//  Bootstrap mirrors iSH's AppDelegate -[AppDelegate boot] invocation
//  order: first access of Roots.instance (imports the bundled Alpine
//  rootfs on first launch), then the kernel boot sequence.
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version. See LICENSE.
//

#import "YOASandbox.h"
#import "AppDelegate.h"
#import "Roots.h"
#import "ISHShellExecutor.h"

#import <signal.h>

// -boot is implemented in iSH's AppDelegate.m but not exposed in its header;
// re-declare so we can drive the kernel boot without iSH's UIApplicationMain.
@interface AppDelegate (YOASandboxBoot)
- (int)boot;
@end

NSString *const YOASandboxStateChangedNotification = @"YOASandboxStateChanged";
NSString *const YOASandboxCommandDidStartNotification = @"YOASandboxCommandDidStart";
NSString *const YOASandboxCommandDidOutputNotification = @"YOASandboxCommandDidOutput";
NSString *const YOASandboxCommandDidFinishNotification = @"YOASandboxCommandDidFinish";

static YOASandboxState _state = YOASandboxStateNotStarted;
static NSString *_bootErrorText = nil;
static dispatch_queue_t _bootQueue;
static BOOL _bootStarted = NO;
static BOOL _bootFinished = NO;
// Boot completions that arrived while the boot was still running; drained
// when the boot settles. A one-shot semaphore would only ever wake the FIRST
// late caller and hang every later tool run forever.
static NSMutableArray<void (^)(NSError * _Nullable)> *_pendingBootCompletions;

@implementation YOASandbox

+ (YOASandboxState)state {
    return _state;
}

+ (NSString *)bootErrorText {
    return _bootErrorText;
}

+ (void)setStateInternal:(YOASandboxState)state errorText:(nullable NSString *)errorText {
    _state = state;
    _bootErrorText = errorText;
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:YOASandboxStateChangedNotification object:nil];
    });
}

+ (void)initialize {
    if (self == [YOASandbox class]) {
        _bootQueue = dispatch_queue_create("app.yourownai.sandbox.boot", DISPATCH_QUEUE_SERIAL);
        _pendingBootCompletions = [NSMutableArray array];
    }
}

+ (void)finishBoot:(nullable NSError *)error
       andComplete:(nullable void(^)(NSError * _Nullable))direct {
    NSArray *pending = nil;
    @synchronized(self) {
        _bootFinished = YES;
        pending = _pendingBootCompletions;
        _pendingBootCompletions = [NSMutableArray array];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (direct) direct(error);
        for (void (^block)(NSError * _Nullable) in pending) {
            block(error);
        }
    });
}

+ (NSError *)bootUnavailableError {
    return [NSError errorWithDomain:@"YOASandbox" code:1
                           userInfo:@{NSLocalizedDescriptionKey: _bootErrorText ?: @"sandbox unavailable"}];
}

+ (void)bootWithProgress:(void(^)(double, NSString *))progress
              completion:(void(^)(NSError *))completion {
    @synchronized(self) {
        if (_bootStarted) {
            if (_bootFinished) {
                // Boot already settled: report from the recorded state.
                BOOL ok = (_state == YOASandboxStateReady);
                NSError *err = ok ? nil : [self bootUnavailableError];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(err);
                });
            } else {
                // Boot still running: queue the completion for the settle.
                if (completion) [_pendingBootCompletions addObject:completion];
            }
            return;
        }
        _bootStarted = YES;
    }

    dispatch_async(_bootQueue, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            if (progress) progress(0.05, @"Preparing sandbox");
        });

        // First access imports the bundled Alpine rootfs on first launch
        // (blocking, no UI dependency in this path). A hard failure trips
        // iSH's own NSAssert; everything else reports through `boot`.
        [Roots instance];

        dispatch_async(dispatch_get_main_queue(), ^{
            if (progress) progress(0.55, @"Booting Linux");
        });

        AppDelegate *ishDelegate = [[AppDelegate alloc] init];
        int err = [ishDelegate boot];
        if (err < 0) {
            NSString *msg = [NSString stringWithFormat:@"iSH kernel boot failed (%d)", err];
            [self setStateInternal:YOASandboxStateFailed errorText:msg];
            NSError *bootError = [NSError errorWithDomain:@"YOASandbox" code:3
                                                 userInfo:@{NSLocalizedDescriptionKey: msg}];
            [self finishBoot:bootError andComplete:completion];
            return;
        }

        [self setStateInternal:YOASandboxStateReady errorText:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (progress) progress(1.0, @"Ready");
        });
        [self finishBoot:nil andComplete:completion];
    });
}

+ (int)runCommand:(NSString *)command
          timeout:(NSTimeInterval)timeout
      lineHandler:(void(^)(NSString *, BOOL))lineHandler
           onStart:(void(^)(int))onStart
       completion:(void(^)(NSInteger, NSError *))completion {
    if (_state != YOASandboxStateReady) {
        NSError *err = [NSError errorWithDomain:@"YOASandbox" code:10
                                       userInfo:@{NSLocalizedDescriptionKey: @"sandbox not ready"}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (onStart) onStart(-1);
            if (completion) completion(-1, err);
        });
        return -1;
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:YOASandboxCommandDidStartNotification
                                                            object:nil
                                                          userInfo:@{@"command": command}];
    });

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        ISHShellExecutionResult *result = [ISHShellExecutor executeCommandSync:command timeout:timeout lineCallback:^(NSString *line, BOOL isStdErr) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [[NSNotificationCenter defaultCenter] postNotificationName:YOASandboxCommandDidOutputNotification
                                                                    object:nil
                                                                  userInfo:@{@"line": line, @"isStdErr": @(isStdErr)}];
                if (lineHandler) lineHandler(line, isStdErr);
            });
        } onStart:^(int pid) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (onStart) onStart(pid);
            });
        }];

        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:YOASandboxCommandDidFinishNotification
                                                                object:nil
                                                              userInfo:@{@"command": command,
                                                                         @"exitCode": @(result.exitCode)}];
            NSError *error = nil;
            if (result.error == ISHShellExecutorErrorTimeout) {
                error = [NSError errorWithDomain:@"YOASandbox" code:ISHShellExecutorErrorTimeout
                                        userInfo:@{NSLocalizedDescriptionKey: @"command timed out"}];
            } else if (result.error != ISHShellExecutorErrorNone) {
                NSString *detail = result.errorOutput.length > 0
                    ? result.errorOutput
                    : [NSString stringWithFormat:@"execution error %ld", (long)result.error];
                error = [NSError errorWithDomain:@"YOASandbox" code:result.error
                                        userInfo:@{NSLocalizedDescriptionKey: detail}];
            }
            if (completion) completion(result.exitCode, error);
        });
    });

    // The real guest pid arrives through onStart; Stop uses it to kill the
    // process. The int return stays 0 for "scheduled" (API compatibility).
    return 0;
}

+ (BOOL)killProcess:(int)pid {
    return [ISHShellExecutor killProcess:pid withSignal:SIGKILL];
}

+ (NSArray<NSString *> *)recentExecutorEvents {
    return [ISHShellExecutor recentEvents];
}

@end
