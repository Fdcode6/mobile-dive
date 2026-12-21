// Adapted from Dive Browser's SkydiveAudio and JuanQuenga/skydive-ios (Apache-2.0).
#import <WebRTC/RTCAudioDevice.h>

NS_ASSUME_NONNULL_BEGIN

/// One per call. The only source is the system sharing picker's microphone
/// track. This device never opens the microphone or changes AVAudioSession.
@interface SoloAudio : NSObject <RTCAudioDevice>
@property(nonatomic) BOOL enabled; // Initially NO. Muting discards queued sound.
- (void)pushPCM:(NSData *)pcm NS_SWIFT_NAME(pushPCM(_:)); // 48 kHz mono Int16 LE
- (void)stop; // Terminal. Even late samples and late enable requests are ignored.

@property(nonatomic, readonly) NSUInteger inputFrames;
@property(nonatomic, readonly) NSUInteger deliveredFrames;
@property(nonatomic, readonly) NSUInteger droppedFrames;
@property(nonatomic, readonly) BOOL hasSignal;
@property(nonatomic, readonly) int32_t lastStatus;
@end

NS_ASSUME_NONNULL_END
