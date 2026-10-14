// Loaded into /usr/bin/perl (an Apple platform binary) so MediaRemote treats us as an
// Apple client; since macOS 15.4 third-party processes can no longer read Now Playing info.
// Protocol: JSON lines on stdout, plain-text commands on stdin. Exits when stdin closes.

#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <stdio.h>
#include <unistd.h>

typedef void (*MRGetInfoFn)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*MRRegisterFn)(dispatch_queue_t);
typedef void (*MRIsPlayingFn)(dispatch_queue_t, void (^)(Boolean));
typedef void (*MRGetClientFn)(dispatch_queue_t, void (^)(id));
typedef CFStringRef (*MRClientBundleFn)(id);
typedef Boolean (*MRSendCommandFn)(unsigned int, CFDictionaryRef);
typedef void (*MRSetElapsedFn)(double);

static MRGetInfoFn gGetInfo;
static MRRegisterFn gRegister;
static MRIsPlayingFn gIsPlaying;
static MRGetClientFn gGetClient;
static MRClientBundleFn gClientBundle;
static MRClientBundleFn gClientParentBundle;
static MRSendCommandFn gSendCommand;
static MRSetElapsedFn gSetElapsed;

static dispatch_queue_t gQueue;
static NSUInteger gLastArtworkHash = 0;
static BOOL gEmitScheduled = NO;

static void writeLine(NSDictionary *payload) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (!data) return;
    fwrite(data.bytes, 1, data.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static id jsonSafe(id value) {
    return value ?: [NSNull null];
}

static void emitNow(void) {
    gEmitScheduled = NO;
    gGetInfo(gQueue, ^(CFDictionaryRef cfInfo) {
        NSDictionary *info = (__bridge NSDictionary *)cfInfo;
        gIsPlaying(gQueue, ^(Boolean playing) {
            gGetClient(gQueue, ^(id client) {
                NSString *bundle = nil;
                if (client) {
                    if (gClientParentBundle) bundle = (__bridge NSString *)gClientParentBundle(client);
                    if (!bundle.length && gClientBundle) bundle = (__bridge NSString *)gClientBundle(client);
                }
                NSMutableDictionary *out = [NSMutableDictionary dictionary];
                out[@"type"] = @"info";
                out[@"playing"] = @(playing);
                out[@"bundle"] = jsonSafe(bundle);
                out[@"title"] = jsonSafe(info[@"kMRMediaRemoteNowPlayingInfoTitle"]);
                out[@"artist"] = jsonSafe(info[@"kMRMediaRemoteNowPlayingInfoArtist"]);
                out[@"album"] = jsonSafe(info[@"kMRMediaRemoteNowPlayingInfoAlbum"]);
                out[@"duration"] = jsonSafe(info[@"kMRMediaRemoteNowPlayingInfoDuration"]);
                out[@"elapsed"] = jsonSafe(info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"]);
                out[@"rate"] = jsonSafe(info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"]);
                out[@"explicit"] = @([info[@"kMRMediaRemoteNowPlayingInfoIsExplicitTrack"] boolValue]);
                NSDate *ts = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
                out[@"timestamp"] = ts ? @([ts timeIntervalSince1970]) : [NSNull null];

                NSData *artwork = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
                NSUInteger hash = artwork ? artwork.hash ^ artwork.length : 0;
                if (hash != gLastArtworkHash) {
                    gLastArtworkHash = hash;
                    out[@"artwork"] = artwork ? [artwork base64EncodedStringWithOptions:0] : @"";
                }
                writeLine(out);
            });
        });
    });
}

static void scheduleEmit(void) {
    if (gEmitScheduled) return;
    gEmitScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_MSEC), gQueue, ^{ emitNow(); });
}

static void handleCommand(NSString *line) {
    NSArray<NSString *> *parts = [line componentsSeparatedByString:@" "];
    NSString *cmd = parts.firstObject;
    if ([cmd isEqualToString:@"play"]) gSendCommand(0, NULL);
    else if ([cmd isEqualToString:@"pause"]) gSendCommand(1, NULL);
    else if ([cmd isEqualToString:@"toggle"]) gSendCommand(2, NULL);
    else if ([cmd isEqualToString:@"next"]) gSendCommand(4, NULL);
    else if ([cmd isEqualToString:@"previous"]) gSendCommand(5, NULL);
    else if ([cmd isEqualToString:@"seek"] && parts.count > 1 && gSetElapsed) gSetElapsed(parts[1].doubleValue);
    else if ([cmd isEqualToString:@"refresh"]) { gLastArtworkHash = 0; scheduleEmit(); }
    if (![cmd isEqualToString:@"refresh"]) scheduleEmit();
}

static void startStdinReader(void) {
    static NSMutableData *buffer;
    buffer = [NSMutableData data];
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, gQueue);
    dispatch_source_set_event_handler(source, ^{
        char chunk[1024];
        ssize_t n = read(STDIN_FILENO, chunk, sizeof(chunk));
        if (n <= 0) exit(0);
        [buffer appendBytes:chunk length:(NSUInteger)n];
        while (true) {
            NSRange nl = [buffer rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0 range:NSMakeRange(0, buffer.length)];
            if (nl.location == NSNotFound) break;
            NSData *lineData = [buffer subdataWithRange:NSMakeRange(0, nl.location)];
            [buffer replaceBytesInRange:NSMakeRange(0, nl.location + 1) withBytes:NULL length:0];
            NSString *line = [[NSString alloc] initWithData:lineData encoding:NSUTF8StringEncoding];
            line = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (line.length) handleCommand(line);
        }
    });
    dispatch_resume(source);
    static dispatch_source_t retained;
    retained = source;
}

static void observe(void *handle, const char *symbol) {
    NSString *__strong *name = (NSString *__strong *)dlsym(handle, symbol);
    NSString *notificationName = name ? *name : [NSString stringWithUTF8String:symbol];
    [NSNotificationCenter.defaultCenter addObserverForName:notificationName object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(gQueue, ^{ scheduleEmit(); });
    }];
}

__attribute__((visibility("default")))
void mr_adapter_run(void) {
    void *handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (!handle) {
        writeLine(@{ @"type": @"error", @"message": @"MediaRemote unavailable" });
        exit(1);
    }
    gGetInfo = (MRGetInfoFn)dlsym(handle, "MRMediaRemoteGetNowPlayingInfo");
    gRegister = (MRRegisterFn)dlsym(handle, "MRMediaRemoteRegisterForNowPlayingNotifications");
    gIsPlaying = (MRIsPlayingFn)dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    gGetClient = (MRGetClientFn)dlsym(handle, "MRMediaRemoteGetNowPlayingClient");
    gClientBundle = (MRClientBundleFn)dlsym(handle, "MRNowPlayingClientGetBundleIdentifier");
    gClientParentBundle = (MRClientBundleFn)dlsym(handle, "MRNowPlayingClientGetParentAppBundleIdentifier");
    gSendCommand = (MRSendCommandFn)dlsym(handle, "MRMediaRemoteSendCommand");
    gSetElapsed = (MRSetElapsedFn)dlsym(handle, "MRMediaRemoteSetElapsedTime");
    if (!gGetInfo || !gRegister || !gIsPlaying || !gGetClient || !gSendCommand) {
        writeLine(@{ @"type": @"error", @"message": @"MediaRemote symbols missing" });
        exit(1);
    }

    gQueue = dispatch_queue_create("mr.adapter", DISPATCH_QUEUE_SERIAL);
    gRegister(gQueue);
    observe(handle, "kMRMediaRemoteNowPlayingInfoDidChangeNotification");
    observe(handle, "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification");
    observe(handle, "kMRMediaRemoteNowPlayingApplicationDidChangeNotification");
    startStdinReader();
    writeLine(@{ @"type": @"ready" });
    dispatch_async(gQueue, ^{ emitNow(); });
    CFRunLoopRun();
}
