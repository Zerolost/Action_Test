#import "WQMCPKeepAlive.h"
#import <TargetConditionals.h>
#if TARGET_OS_IOS
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#endif

NSString *const WQMCPKeepAlivePreference = @"WQMCPKeepAliveEnabled";

#if TARGET_OS_IOS

@interface WQMCPKeepAliveKeeper : NSObject <AVAudioPlayerDelegate>
@property (nonatomic, strong, nullable) AVAudioPlayer *player;
@property (nonatomic, strong, nullable) NSURL *soundURL;
@property (nonatomic) BOOL wanted;
@end

@implementation WQMCPKeepAliveKeeper

+ (instancetype)shared
{
    static WQMCPKeepAliveKeeper *keeper;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keeper = [WQMCPKeepAliveKeeper new];
        [NSNotificationCenter.defaultCenter addObserver:keeper selector:@selector(interrupted:)
            name:AVAudioSessionInterruptionNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:keeper selector:@selector(foreground)
            name:UIApplicationWillEnterForegroundNotification object:nil];
    });
    return keeper;
}

- (NSURL *)silentSoundURL
{
    if (self.soundURL) return self.soundURL;
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"wq-mcp-silence.wav"];
    NSMutableData *data = [NSMutableData dataWithCapacity:16044];
    const uint32_t sampleRate = 8000, dataBytes = 16000, riffSize = 36 + dataBytes, fmtSize = 16;
    const uint16_t format = 1, channels = 1, bits = 16, blockAlign = 2, byteRate = sampleRate * 2;
    const uint32_t byteRateValue = byteRate;
    [data appendBytes:"RIFF" length:4];
    [data appendBytes:&riffSize length:4];
    [data appendBytes:"WAVEfmt " length:8];
    [data appendBytes:&fmtSize length:4];
    [data appendBytes:&format length:2];
    [data appendBytes:&channels length:2];
    [data appendBytes:&sampleRate length:4];
    [data appendBytes:&byteRateValue length:4];
    [data appendBytes:&blockAlign length:2];
    [data appendBytes:&bits length:2];
    [data appendBytes:"data" length:4];
    [data appendBytes:&dataBytes length:4];
    [data increaseLengthBy:dataBytes];
    if (![data writeToFile:path atomically:YES]) return nil;
    self.soundURL = [NSURL fileURLWithPath:path];
    return self.soundURL;
}

- (void)start
{
    self.wanted = YES;
    AVAudioSession *session = AVAudioSession.sharedInstance;
    NSError *error = nil;
    BOOL ok = [session setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault
        options:AVAudioSessionCategoryOptionMixWithOthers error:&error] &&
        [session setActive:YES error:&error];
    if (!ok) return;
    if (!self.player) {
        NSURL *url = [self silentSoundURL];
        self.player = url ? [[AVAudioPlayer alloc] initWithContentsOfURL:url error:&error] : nil;
        self.player.numberOfLoops = -1;
        self.player.volume = 0.0;
        self.player.delegate = self;
        [self.player prepareToPlay];
    }
    if (self.player && !self.player.isPlaying) [self.player play];
}

- (void)stop
{
    self.wanted = NO;
    [self.player stop];
    self.player = nil;
    [AVAudioSession.sharedInstance setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
}

- (void)interrupted:(NSNotification *)notification
{
    NSNumber *type = notification.userInfo[AVAudioSessionInterruptionTypeKey];
    if ([type unsignedIntegerValue] == AVAudioSessionInterruptionTypeEnded && self.wanted) [self start];
}

- (void)foreground
{
    if (self.wanted) [self start];
}

- (void)audioPlayerDecodeErrorDidOccur:(AVAudioPlayer *)player error:(nullable NSError *)error
{
    (void)player;
    (void)error;
    if (self.wanted) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.wanted) [self start];
    });
}

@end

#endif

BOOL WQMCPKeepAliveEnabled(void)
{
    return [NSUserDefaults.standardUserDefaults boolForKey:WQMCPKeepAlivePreference];
}

void WQMCPKeepAliveSetEnabled(BOOL enabled)
{
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:WQMCPKeepAlivePreference];
#if TARGET_OS_IOS
    if (enabled) [WQMCPKeepAliveKeeper.shared start];
    else [WQMCPKeepAliveKeeper.shared stop];
#endif
}

void WQMCPKeepAliveResumeIfEnabled(void)
{
#if TARGET_OS_IOS
    if (WQMCPKeepAliveEnabled()) [WQMCPKeepAliveKeeper.shared start];
#endif
}
