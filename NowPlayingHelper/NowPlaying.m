// What's playing on this Mac, for AgentX's island.
//
// macOS only tells its own programs what's playing (since 15.4), so AgentX loads this
// small library into one of them (/usr/bin/perl, see Island/NowPlaying.swift) and reads
// what it prints: one JSON object per line. It takes simple commands on standard input
// ("toggle", "next", "skip -15", "seek 42") and ends when AgentX closes that.
//
// It reads the title, artist, times and cover of what's playing, which buttons its player
// has, and nothing else.

#import <Foundation/Foundation.h>
#import <dlfcn.h>

@interface MRArtwork : NSObject
- (NSData *)imageData;
@end

@interface MRClient : NSObject
- (NSString *)bundleIdentifier;
- (NSString *)parentApplicationBundleIdentifier;
@end

@interface MRPlayerPath : NSObject
- (MRClient *)client;
@end

@interface MRContentItem : NSObject
- (NSDictionary *)nowPlayingInfo;
@end

@interface MRCommandInfo : NSObject
- (unsigned)command;
- (BOOL)isEnabled;
- (NSDictionary *)options;
@end

@interface MRNowPlayingRequest : NSObject
+ (MRContentItem *)localNowPlayingItem;
+ (MRPlayerPath *)localNowPlayingPlayerPath;
+ (BOOL)localIsPlaying;
+ (NSArray *)localSupportedCommands;
- (void)requestNowPlayingItemArtworkWithCompletion:(void (^)(MRArtwork *, NSError *))completion;
@end

typedef void (*RegisterFunction)(dispatch_queue_t);
typedef void (*WantFunction)(Boolean);
typedef Boolean (*CommandFunction)(int, CFDictionaryRef);
typedef void (*SeekFunction)(double);

static Class Request;
static CommandFunction sendCommand;
static SeekFunction seekTo;
static NSDictionary *lastSent;
static NSDate *lastSentAt;
static NSString *coverSentFor;
static BOOL isLookPlanned;

// macOS's numbers for them.
enum { NextTrack = 4, PreviousTrack = 5, SkipForward = 17, SkipBackward = 18 };
static NSString *const SkipInterval = @"kMRMediaRemoteOptionSkipInterval";

static void print(NSDictionary *message) {
    // Anything JSON can't hold would end the helper: better to skip one message.
    if (![NSJSONSerialization isValidJSONObject:message]) return;
    NSData *data = [NSJSONSerialization dataWithJSONObject:message options:0 error:nil];
    if (!data) return;
    fwrite(data.bytes, 1, data.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static id field(NSDictionary *info, NSString *name, Class kind) {
    id value = info[[@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:name]];
    return [value isKindOfClass:kind] ? value : nil;
}

/// 0 when it isn't there, or isn't a number to count with: Chrome says a length is infinite when it doesn't know it.
static double number(NSDictionary *info, NSString *name) {
    double value = [field(info, name, NSNumber.class) doubleValue];
    return isfinite(value) ? value : 0;
}

/// What the player accepts right now: a website often has no next track. `skip` is how many seconds it likes to skip, or 0.
static NSArray<NSNumber *> *accepted(double *skip) {
    *skip = 0;
    if (![Request respondsToSelector:@selector(localSupportedCommands)]) return @[];
    NSMutableSet *numbers = [NSMutableSet set];
    for (MRCommandInfo *info in [Request localSupportedCommands]) {
        if (![info respondsToSelector:@selector(command)] || ![info respondsToSelector:@selector(isEnabled)] || !info.isEnabled) continue;
        [numbers addObject:@(info.command)];
        if (info.command != SkipForward && info.command != SkipBackward) continue;
        NSDictionary *options = [info respondsToSelector:@selector(options)] ? info.options : nil;
        id seconds = [options isKindOfClass:NSDictionary.class] ? options[SkipInterval] : nil;
        if ([seconds isKindOfClass:NSArray.class]) seconds = [seconds firstObject];
        if ([seconds isKindOfClass:NSNumber.class] && isfinite([seconds doubleValue])) *skip = [seconds doubleValue];
    }
    return [numbers.allObjects sortedArrayUsingSelector:@selector(compare:)];
}

static void sendCover(NSString *track, int triesLeft) {
    [[[Request alloc] init] requestNowPlayingItemArtworkWithCompletion:^(MRArtwork *artwork, NSError *error) {
        NSData *data = [artwork respondsToSelector:@selector(imageData)] ? artwork.imageData : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![coverSentFor isEqualToString:track]) return;   // something else plays by now
            if (data.length > 0 && data.length < 12 * 1024 * 1024) {
                print(@{ @"cover": [data base64EncodedStringWithOptions:0], @"track": track });
            } else if (triesLeft > 0) {
                // Web players often send the picture a moment after the title.
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                    if ([coverSentFor isEqualToString:track]) sendCover(track, triesLeft - 1);
                });
            }
        });
    }];
}

static void look(void) {
    NSDictionary *info = [[Request localNowPlayingItem] nowPlayingInfo];
    NSString *title = field(info, @"Title", NSString.class);
    if (title.length == 0) {
        if (lastSent.count > 0 || !lastSentAt) print(@{ @"playing": @NO });
        lastSent = @{};
        lastSentAt = [NSDate date];
        coverSentFor = nil;
        return;
    }
    NSString *artist = field(info, @"Artist", NSString.class) ?: @"", *album = field(info, @"Album", NSString.class) ?: @"";
    MRClient *client = [[Request localNowPlayingPlayerPath] client];
    NSString *app = @"";
    if ([client respondsToSelector:@selector(parentApplicationBundleIdentifier)]) app = client.parentApplicationBundleIdentifier ?: @"";
    if (app.length == 0) app = client.bundleIdentifier ?: @"";
    BOOL isPlaying = [Request localIsPlaying];
    double rate = number(info, @"PlaybackRate"), elapsed = number(info, @"ElapsedTime");
    NSDate *measured = field(info, @"Timestamp", NSDate.class);
    if (isPlaying && measured) elapsed += MAX(0, -measured.timeIntervalSinceNow) * (rate > 0 ? rate : 1);

    double skip = 0;
    NSArray *accepts = accepted(&skip);

    NSString *track = [NSString stringWithFormat:@"%@|%@|%@|%@", app, title, artist, album];
    NSDictionary *fixed = @{ @"track": track, @"title": title, @"artist": artist, @"album": album, @"app": app,
                             @"duration": @(number(info, @"Duration")), @"playing": @(isPlaying), @"rate": @(rate),
                             @"accepts": accepts, @"skip": @(skip) };
    // The same as before, and where it should be by now: nothing to say.
    double expected = [lastSent[@"elapsed"] doubleValue] + ([lastSent[@"playing"] boolValue] ? -lastSentAt.timeIntervalSinceNow * (rate > 0 ? rate : 1) : 0);
    NSMutableDictionary *before = [lastSent mutableCopy];
    [before removeObjectForKey:@"elapsed"];
    if (!lastSentAt || ![before isEqualToDictionary:fixed] || fabs(expected - elapsed) > 1.5) {
        NSMutableDictionary *message = [fixed mutableCopy];
        message[@"elapsed"] = @(elapsed);
        print(message);
        lastSent = message;
        lastSentAt = [NSDate date];
    }
    if (![coverSentFor isEqualToString:track]) {
        coverSentFor = track;
        sendCover(track, 4);
    }
}

/// Changes come in bursts: look once for each.
static void lookSoon(void) {
    if (isLookPlanned) return;
    isLookPlanned = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        isLookPlanned = NO;
        look();
    });
}

/// AgentX already shows where it should be now. Say where it really is, also if the player did something else.
static void lookAfterMoving(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 900 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        lastSentAt = nil;
        look();
    });
}

static void obey(NSString *line) {
    NSArray<NSString *> *words = [line componentsSeparatedByString:@" "];
    NSDictionary *commands = @{ @"play": @0, @"pause": @1, @"toggle": @2, @"next": @(NextTrack), @"previous": @(PreviousTrack) };
    NSNumber *command = commands[words.firstObject];
    if (command && sendCommand) sendCommand(command.intValue, NULL);
    if ([words.firstObject isEqualToString:@"seek"] && words.count == 2 && seekTo) seekTo(MAX(0, words[1].doubleValue));
    if ([@[ @"seek", @"skip" ] containsObject:words.firstObject]) lookAfterMoving();
    if ([words.firstObject isEqualToString:@"skip"] && words.count == 2 && sendCommand) {
        double seconds = words[1].doubleValue;
        sendCommand(seconds < 0 ? SkipBackward : SkipForward, (__bridge CFDictionaryRef)@{ SkipInterval: @(fabs(seconds)) });
    }
    lookSoon();
}

__attribute__((visibility("default"))) void agentx_now_playing(void) {
    @autoreleasepool {
        [[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/MediaRemote.framework"] load];
        Request = NSClassFromString(@"MRNowPlayingRequest");
        if (!Request || ![Request respondsToSelector:@selector(localNowPlayingItem)] || ![Request respondsToSelector:@selector(localIsPlaying)]) {
            print(@{ @"error": @"This version of macOS doesn't say what's playing." });
            return;
        }
        sendCommand = (CommandFunction)dlsym(RTLD_DEFAULT, "MRMediaRemoteSendCommand");
        seekTo = (SeekFunction)dlsym(RTLD_DEFAULT, "MRMediaRemoteSetElapsedTime");
        RegisterFunction listen = (RegisterFunction)dlsym(RTLD_DEFAULT, "MRMediaRemoteRegisterForNowPlayingNotifications");
        if (listen) listen(dispatch_get_main_queue());
        WantFunction wantCommands = (WantFunction)dlsym(RTLD_DEFAULT, "MRMediaRemoteSetWantsSupportedCommandsChangedNotifications");
        if (wantCommands) wantCommands(true);
        for (NSString *name in @[ @"kMRMediaRemoteNowPlayingInfoDidChangeNotification", @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                                  @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification", @"kMRMediaRemoteSupportedCommandsDidChangeNotification",
                                  @"kMRMediaRemotePlayerSupportedCommandsDidChangeNotification" ]) {
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { lookSoon(); }];
        }
        // In case a change wasn't announced.
        [NSTimer scheduledTimerWithTimeInterval:4 repeats:YES block:^(NSTimer *timer) { look(); }].tolerance = 1;
        look();

        [NSThread detachNewThreadWithBlock:^{
            char line[128];
            while (fgets(line, sizeof line, stdin)) {
                NSString *text = [@(line) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                if (text.length > 0) dispatch_async(dispatch_get_main_queue(), ^{ obey(text); });
            }
            exit(0);   // AgentX is gone
        }];
        CFRunLoopRun();
    }
}
