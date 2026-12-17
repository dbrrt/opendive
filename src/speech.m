#import <AVFoundation/AVFoundation.h>
#import <Speech/Speech.h>

#include "appkit.h"

static AVAudioEngine *engine;
static SFSpeechRecognizer *recognizer;
static SFSpeechAudioBufferRecognitionRequest *request;
static SFSpeechRecognitionTask *task;
static BOOL listening = NO;
static BOOL delivered = NO;
static NSString *latest = @"";

static void setListening(BOOL on) {
    listening = on;
    opendive_set_listening(on);
}

static void halt(void) {
    if (engine.isRunning) [engine stop];
    if (listening) [engine.inputNode removeTapOnBus:0];
    [request endAudio];
    setListening(NO);
}

static void deliver(NSString *text) {
    if (delivered) return;
    const char *utf8 = text.UTF8String;
    if (!utf8 || utf8[0] == 0) {
        opendive_set_status("Didn't catch that.");
        opendive_set_busy(false);
        return;
    }
    delivered = YES;
    opendive_set_field(utf8);
    opendive_set_busy(true);
    opendive_on_submit(utf8);
}

static void startEngine(void) {
    NSError *error = nil;
    recognizer = [[SFSpeechRecognizer alloc] initWithLocale:NSLocale.currentLocale];
    if (!recognizer.available) {
        opendive_set_status("Speech recognition isn't available right now.");
        return;
    }
    engine = [[AVAudioEngine alloc] init];
    request = [[SFSpeechAudioBufferRecognitionRequest alloc] init];
    request.shouldReportPartialResults = YES;
    if (recognizer.supportsOnDeviceRecognition) request.requiresOnDeviceRecognition = YES;
    AVAudioInputNode *input = engine.inputNode;
    AVAudioFormat *format = [input outputFormatForBus:0];
    if (format.channelCount == 0) {
        opendive_set_status("Let OpenDive hear you. Turn on the microphone in System Settings, then try again.");
        return;
    }
    [input installTapOnBus:0 bufferSize:1024 format:format block:^(AVAudioPCMBuffer *buffer, AVAudioTime *when) {
        (void)when;
        [request appendAudioPCMBuffer:buffer];
    }];
    [engine prepare];
    if (![engine startAndReturnError:&error]) {
        opendive_set_status("Let OpenDive hear you. Turn on the microphone in System Settings, then try again.");
        return;
    }
    delivered = NO;
    setListening(YES);
    opendive_set_status("Listening\u2026");
    opendive_set_field("");
    task = [recognizer recognitionTaskWithRequest:request resultHandler:^(SFSpeechRecognitionResult *result, NSError *recogError) {
        NSString *text = result.bestTranscription.formattedString;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (text.length > 0) latest = [text copy];
            if (text.length > 0 && listening) opendive_set_field(text.UTF8String);
            if (result.isFinal) {
                halt();
                deliver(text ?: @"");
            } else if (recogError && !listening) {
                deliver(text ?: @"");
            }
        });
    }];
}

static void begin(void) {
    [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus status) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (status != SFSpeechRecognizerAuthorizationStatusAuthorized) {
                opendive_set_status("Let OpenDive hear you. Turn on Speech Recognition in System Settings, then try again.");
                return;
            }
            [AVAudioApplication requestRecordPermissionWithCompletionHandler:^(BOOL granted) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (!granted) {
                        opendive_set_status("Let OpenDive hear you. Turn on the microphone in System Settings, then try again.");
                        return;
                    }
                    startEngine();
                });
            }];
        });
    }];
}

void opendive_toggle_listen(void) {
    if (listening) {
        halt();
        opendive_set_status("Working\u2026");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (!delivered) deliver(latest);
        });
        return;
    }
    begin();
}
