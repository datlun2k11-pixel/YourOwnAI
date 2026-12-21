//
//  YOASandbox.h
//  YourOwnAI
//
//  Bridge between Swift and the embedded iSH ARM64 sandbox.
//  Boots the guest kernel on a background queue and exposes command
//  execution (used by the `run_shell` tool and the Terminal screen).
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version. See LICENSE.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, YOASandboxState) {
    YOASandboxStateNotStarted = 0,
    YOASandboxStateBootstrapping,   // root import + kernel boot in progress
    YOASandboxStateReady,           // guest kernel running, commands accepted
    YOASandboxStateFailed,
    YOASandboxStateDisabled,        // user turned the sandbox off
};

extern NSString *const YOASandboxStateChangedNotification;
extern NSString *const YOASandboxCommandDidStartNotification;   // userInfo: command
extern NSString *const YOASandboxCommandDidOutputNotification;  // userInfo: line, isStdErr
extern NSString *const YOASandboxCommandDidFinishNotification;  // userInfo: exitCode, command

@interface YOASandbox : NSObject

/// Current sandbox state (KVO-observable, also posted via notification).
@property (class, nonatomic, readonly) YOASandboxState state;

/// Last boot error, if state == YOASandboxStateFailed.
@property (class, nonatomic, readonly, nullable) NSString *bootErrorText;

/// Boot the sandbox exactly once. Progress/completion are called on the main
/// queue. Safe to call repeatedly; subsequent calls observe the same boot.
+ (void)bootWithProgress:(nullable void(^)(double fraction, NSString *stage))progress
              completion:(nullable void(^)(NSError * _Nullable error))completion;

/// Run a command in the guest (`/bin/sh -c "command"`).
/// Line callbacks arrive live; completion carries the full result.
+ (int)runCommand:(NSString *)command
          timeout:(NSTimeInterval)timeout
        lineHandler:(nullable void(^)(NSString *line, BOOL isStdErr))lineHandler
           onStart:(nullable void(^)(int pid))onStart
         completion:(void(^)(NSInteger exitCode, NSError * _Nullable error))completion;

/// Kill a guest process by pid (stop button / timeouts).
+ (BOOL)killProcess:(int)pid;

/// Last executor lifecycle events (spawn/exit/finalize/timeout) for the
/// diagnostics screen.
+ (NSArray<NSString *> *)recentExecutorEvents;

@end

NS_ASSUME_NONNULL_END
