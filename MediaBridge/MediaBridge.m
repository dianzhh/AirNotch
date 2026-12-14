#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#include <dlfcn.h>
#include <unistd.h>

typedef void (*MRRegisterFn)(dispatch_queue_t);
typedef void (*MRGetInfoFn)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*MRGetPlayingFn)(dispatch_queue_t, void (^)(Boolean));
typedef void (*MRGetPIDFn)(dispatch_queue_t, void (^)(int));
typedef Boolean (*MRSendCommandFn)(int, CFDictionaryRef);
typedef Boolean (*MRSetElapsedTimeFn)(double);

static MRRegisterFn fnRegister = NULL;
static MRGetInfoFn fnGetInfo = NULL;
static MRGetPlayingFn fnGetPlaying = NULL;
static MRGetPIDFn fnGetPID = NULL;
static MRSendCommandFn fnSendCommand = NULL;
static MRSetElapsedTimeFn fnSetElapsedTime = NULL;

static NSString *symStr(void *handle, const char *name, NSString *fallback) {
    CFStringRef *ptr = (CFStringRef *)dlsym(handle, name);
    if (ptr && *ptr) {
        return (__bridge NSString *)(*ptr);
    }
    return fallback;
}

static NSString *kTitleKey, *kArtistKey, *kAlbumKey, *kDurationKey;
static NSString *kElapsedKey, *kRateKey, *kTimestampKey, *kArtworkKey;
static NSString *kInfoChangedNotif, *kPlayingChangedNotif, *kAppChangedNotif;

static dispatch_queue_t gSerialQueue;
static uint64_t gLastArtworkHash = 0;
static BOOL gEmitScheduled = NO;

static uint64_t fnv1aHash(const void *bytes, size_t len) {
    const uint8_t *p = (const uint8_t *)bytes;
    uint64_t h = 14695981039346656037ULL;
    size_t step = len > 4096 ? (len / 1024) : 1;
    for (size_t i = 0; i < len; i += step) {
        h ^= (uint64_t)p[i];
        h *= 1099511628211ULL;
    }
    h ^= (uint64_t)len;
    return h == 0 ? 1 : h;
}

static void emitCurrentState(BOOL forceArtwork) {
    if (!fnGetInfo || !fnGetPlaying || !fnGetPID) return;

    fnGetPID(gSerialQueue, ^(int pid) {
        fnGetPlaying(gSerialQueue, ^(Boolean isPlaying) {
            fnGetInfo(gSerialQueue, ^(CFDictionaryRef cfInfo) {
                @autoreleasepool {
                    NSDictionary *info = (__bridge NSDictionary *)cfInfo;
                    NSMutableDictionary *out = [NSMutableDictionary dictionary];
                    out[@"type"] = @"state";
                    out[@"pid"] = @(pid);
                    out[@"isPlaying"] = isPlaying ? @YES : @NO;

                    if (pid > 0) {
                        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
                        if (app.bundleIdentifier) out[@"bundleId"] = app.bundleIdentifier;
                        if (app.localizedName) out[@"appName"] = app.localizedName;
                    }

                    NSString *title = info[kTitleKey];
                    NSString *artist = info[kArtistKey];
                    NSString *album = info[kAlbumKey];
                    NSNumber *duration = info[kDurationKey];
                    NSNumber *elapsed = info[kElapsedKey];
                    NSNumber *rate = info[kRateKey];
                    id tsObj = info[kTimestampKey];
                    NSData *artData = info[kArtworkKey];

                    out[@"title"] = [title isKindOfClass:[NSString class]] ? title : @"";
                    out[@"artist"] = [artist isKindOfClass:[NSString class]] ? artist : @"";
                    out[@"album"] = [album isKindOfClass:[NSString class]] ? album : @"";
                    out[@"duration"] = [duration isKindOfClass:[NSNumber class]] ? duration : @(0);
                    out[@"elapsedTime"] = [elapsed isKindOfClass:[NSNumber class]] ? elapsed : @(0);
                    out[@"playbackRate"] = [rate isKindOfClass:[NSNumber class]] ? rate : @(isPlaying ? 1.0 : 0.0);

                    if ([tsObj isKindOfClass:[NSDate class]]) {
                        out[@"timestamp"] = @([(NSDate *)tsObj timeIntervalSince1970]);
                    } else {
                        out[@"timestamp"] = @([[NSDate date] timeIntervalSince1970]);
                    }

                    if ([artData isKindOfClass:[NSData class]] && artData.length > 0) {
                        uint64_t h = fnv1aHash(artData.bytes, artData.length);
                        if (!forceArtwork && h == gLastArtworkHash) {
                            out[@"artworkSame"] = @YES;
                        } else {
                            gLastArtworkHash = h;
                            NSData *encodedData = artData;
                            // Downscale huge images (> 300KB) so IPC stays tiny
                            if (artData.length > 300 * 1024) {
                                NSImage *img = [[NSImage alloc] initWithData:artData];
                                if (img && img.size.width > 0) {
                                    NSSize target = NSMakeSize(240, 240);
                                    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
                                        initWithBitmapDataPlanes:NULL
                                        pixelsWide:(NSInteger)target.width
                                        pixelsHigh:(NSInteger)target.height
                                        bitsPerSample:8
                                        samplesPerPixel:4
                                        hasAlpha:YES
                                        isPlanar:NO
                                        colorSpaceName:NSCalibratedRGBColorSpace
                                        bytesPerRow:0
                                        bitsPerPixel:0];
                                    if (rep) {
                                        [NSGraphicsContext saveGraphicsState];
                                        [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:rep]];
                                        [img drawInRect:NSMakeRect(0, 0, target.width, target.height)
                                               fromRect:NSZeroRect
                                              operation:NSCompositingOperationCopy
                                               fraction:1.0];
                                        [NSGraphicsContext restoreGraphicsState];
                                        NSData *jpg = [rep representationUsingType:NSBitmapImageFileTypeJPEG properties:@{NSImageCompressionFactor: @(0.82)}];
                                        if (jpg.length > 0) encodedData = jpg;
                                    }
                                }
                            }
                            out[@"artworkBase64"] = [encodedData base64EncodedStringWithOptions:0];
                        }
                    } else {
                        gLastArtworkHash = 0;
                        out[@"artworkClear"] = @YES;
                    }

                    NSError *err = nil;
                    NSData *json = [NSJSONSerialization dataWithJSONObject:out options:0 error:&err];
                    if (json && !err) {
                        fwrite(json.bytes, 1, json.length, stdout);
                        fputc('\n', stdout);
                        fflush(stdout);
                    }
                }
            });
        });
    });
}

static void scheduleEmit(void) {
    dispatch_async(gSerialQueue, ^{
        if (gEmitScheduled) return;
        gEmitScheduled = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(45 * NSEC_PER_MSEC)), gSerialQueue, ^{
            gEmitScheduled = NO;
            emitCurrentState(NO);
        });
    });
}

static void handleCommandLine(NSString *line) {
    NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return;

    if ([trimmed isEqualToString:@"play"]) {
        if (fnSendCommand) fnSendCommand(0, NULL);
    } else if ([trimmed isEqualToString:@"pause"]) {
        if (fnSendCommand) fnSendCommand(1, NULL);
    } else if ([trimmed isEqualToString:@"toggle"]) {
        if (fnSendCommand) fnSendCommand(2, NULL);
    } else if ([trimmed isEqualToString:@"stop"]) {
        if (fnSendCommand) fnSendCommand(3, NULL);
    } else if ([trimmed isEqualToString:@"next"]) {
        if (fnSendCommand) fnSendCommand(4, NULL);
    } else if ([trimmed isEqualToString:@"prev"]) {
        if (fnSendCommand) fnSendCommand(5, NULL);
    } else if ([trimmed hasPrefix:@"seek "]) {
        double sec = [[trimmed substringFromIndex:5] doubleValue];
        if (fnSetElapsedTime) fnSetElapsedTime(sec);
        scheduleEmit();
    } else if ([trimmed isEqualToString:@"refresh"]) {
        dispatch_async(gSerialQueue, ^{
            emitCurrentState(YES);
        });
    } else if ([trimmed isEqualToString:@"quit"]) {
        exit(0);
    }
}

int airnotch_media_bridge_run(int oneshot) {
    @autoreleasepool {
        void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
        if (!h) {
            fprintf(stderr, "Failed to load MediaRemote.framework\n");
            return 1;
        }

        fnRegister = (MRRegisterFn)dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications");
        fnGetInfo = (MRGetInfoFn)dlsym(h, "MRMediaRemoteGetNowPlayingInfo");
        fnGetPlaying = (MRGetPlayingFn)dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
        fnGetPID = (MRGetPIDFn)dlsym(h, "MRMediaRemoteGetNowPlayingApplicationPID");
        fnSendCommand = (MRSendCommandFn)dlsym(h, "MRMediaRemoteSendCommand");
        fnSetElapsedTime = (MRSetElapsedTimeFn)dlsym(h, "MRMediaRemoteSetElapsedTime");

        kTitleKey = symStr(h, "kMRMediaRemoteNowPlayingInfoTitle", @"kMRMediaRemoteNowPlayingInfoTitle");
        kArtistKey = symStr(h, "kMRMediaRemoteNowPlayingInfoArtist", @"kMRMediaRemoteNowPlayingInfoArtist");
        kAlbumKey = symStr(h, "kMRMediaRemoteNowPlayingInfoAlbum", @"kMRMediaRemoteNowPlayingInfoAlbum");
        kDurationKey = symStr(h, "kMRMediaRemoteNowPlayingInfoDuration", @"kMRMediaRemoteNowPlayingInfoDuration");
        kElapsedKey = symStr(h, "kMRMediaRemoteNowPlayingInfoElapsedTime", @"kMRMediaRemoteNowPlayingInfoElapsedTime");
        kRateKey = symStr(h, "kMRMediaRemoteNowPlayingInfoPlaybackRate", @"kMRMediaRemoteNowPlayingInfoPlaybackRate");
        kTimestampKey = symStr(h, "kMRMediaRemoteNowPlayingInfoTimestamp", @"kMRMediaRemoteNowPlayingInfoTimestamp");
        kArtworkKey = symStr(h, "kMRMediaRemoteNowPlayingInfoArtworkData", @"kMRMediaRemoteNowPlayingInfoArtworkData");

        kInfoChangedNotif = symStr(h, "kMRMediaRemoteNowPlayingInfoDidChangeNotification", @"kMRMediaRemoteNowPlayingInfoDidChangeNotification");
        kPlayingChangedNotif = symStr(h, "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification", @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification");
        kAppChangedNotif = symStr(h, "kMRMediaRemoteNowPlayingApplicationDidChangeNotification", @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification");

        gSerialQueue = dispatch_queue_create("com.dianzh.airnotch.mediabridge", DISPATCH_QUEUE_SERIAL);

        if (oneshot) {
            emitCurrentState(YES);
            dispatch_async(gSerialQueue, ^{
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(250 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                    exit(0);
                });
            });
            CFRunLoopRun();
            return 0;
        }

        if (fnRegister) {
            fnRegister(gSerialQueue);
        }

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        for (NSString *notifName in @[kInfoChangedNotif, kPlayingChangedNotif, kAppChangedNotif]) {
            [nc addObserverForName:notifName object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
                scheduleEmit();
            }];
        }

        // Listen for commands on STDIN; automatically exit on EOF when parent terminates
        NSMutableData *stdinBuf = [NSMutableData data];
        dispatch_source_t readSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, gSerialQueue);
        dispatch_source_set_event_handler(readSrc, ^{
            uint8_t tmp[512];
            ssize_t n = read(STDIN_FILENO, tmp, sizeof(tmp));
            if (n <= 0) {
                // Parent closed pipe or exited -> self-terminate cleanly
                exit(0);
            }
            [stdinBuf appendBytes:tmp length:(NSUInteger)n];
            while (YES) {
                const uint8_t *bytes = (const uint8_t *)stdinBuf.bytes;
                NSUInteger len = stdinBuf.length;
                NSUInteger nlIdx = NSNotFound;
                for (NSUInteger i = 0; i < len; i++) {
                    if (bytes[i] == '\n') {
                        nlIdx = i;
                        break;
                    }
                }
                if (nlIdx == NSNotFound) break;
                NSData *lineData = [stdinBuf subdataWithRange:NSMakeRange(0, nlIdx)];
                [stdinBuf replaceBytesInRange:NSMakeRange(0, nlIdx + 1) withBytes:NULL length:0];
                NSString *line = [[NSString alloc] initWithData:lineData encoding:NSUTF8StringEncoding];
                if (line) handleCommandLine(line);
            }
        });
        dispatch_resume(readSrc);

        // Emit initial state immediately
        dispatch_async(gSerialQueue, ^{
            emitCurrentState(YES);
        });

        CFRunLoopRun();
    }
    return 0;
}

int airnotch_media_bridge_loop(void) {
    return airnotch_media_bridge_run(0);
}

int airnotch_media_bridge_once(void) {
    return airnotch_media_bridge_run(1);
}
