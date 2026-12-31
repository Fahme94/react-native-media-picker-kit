#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <XCTest/XCTest.h>

/// An iOS simulator presents a camera for UIImagePickerController but has no
/// capture pipeline behind it: the shutter never fires the delegate, so every
/// line of the module that runs *after* the shutter is unreachable there. These
/// tests call that delegate directly with the same info dictionaries the camera
/// produces, which exercises the real temp-file write, asset builder and crop
/// hand-off on a simulator. What they deliberately do not cover is the camera
/// itself — that a real shutter calls this delegate at all still needs hardware.
///
/// Only a few entry points are needed, so they are declared here and the class
/// is reached by name; the test target then has no build dependency on the pod.
@protocol MediaPickerProbe <NSObject>
- (void)imagePickerController:(UIImagePickerController *)picker
    didFinishPickingMediaWithInfo:(NSDictionary *)info;
- (void)cropViewController:(id)cropViewController
            didCropToImage:(UIImage *)image
                  withRect:(CGRect)cropRect
                     angle:(NSInteger)angle;
- (void)cropViewController:(id)cropViewController didFinishCancelled:(BOOL)cancelled;
- (void)cancelCompression:(void (^)(id))resolve
                   reject:(void (^)(NSString *, NSString *, NSError *))reject;
- (void)cleanTempFiles:(NSString *)path
               resolve:(void (^)(id))resolve
                reject:(void (^)(NSString *, NSString *, NSError *))reject;
- (BOOL)claim:(void (^)(id))resolve options:(NSDictionary *)options;
- (void)pickMedia:(NSDictionary *)options
          resolve:(void (^)(id))resolve
           reject:(void (^)(NSString *, NSString *, NSError *))reject;
- (void)cropImage:(NSDictionary *)options
          resolve:(void (^)(id))resolve
           reject:(void (^)(NSString *, NSString *, NSError *))reject;
- (void)compressMedia:(NSDictionary *)options
              resolve:(void (^)(id))resolve
               reject:(void (^)(NSString *, NSString *, NSError *))reject;
- (void)picker:(id)picker didFinishPicking:(NSArray *)results;
@end

/// PHPickerResult cannot be made outside the picker. These two properties are all
/// the module reads from one, so this stands in for it.
@interface StubPick : NSObject
@property (nonatomic, strong) NSItemProvider *itemProvider;
@property (nonatomic, copy) NSString *assetIdentifier;
@end

@implementation StubPick
@end

/// The helper classes, reached by name for the same reason as the module.
@protocol MPKCropperProbe <NSObject>
+ (UIImage *)outputForCrop:(UIImage *)image options:(NSDictionary *)options;
+ (CGRect)rect:(CGRect)rect onPhotoOfSize:(CGSize)size turnedBy:(NSInteger)angle;
@end

@protocol MPKImageProcessingProbe <NSObject>
+ (NSString *)processImageAtPath:(NSString *)path
                         options:(NSDictionary *)options
                            mime:(NSString **)mime;
@end

@protocol MPKResultsProbe <NSObject>
+ (NSDictionary *)successWithAssets:(NSArray *)assets deselected:(NSArray *)deselected;
@end

@interface CaptureDelegateTests : XCTestCase
@end

@implementation CaptureDelegateTests

#pragma mark - helpers

/// captureMedia stores the promise and the options before it presents the
/// camera, so setting them directly puts the module in exactly the state the
/// delegate would find without needing a camera to get there.
- (id<MediaPickerProbe>)moduleWithOptions:(NSDictionary *)options
                                 onResult:(void (^)(NSDictionary *))onResult
{
  id module = [[NSClassFromString(@"MediaPicker") alloc] init];
  XCTAssertNotNil(module, @"MediaPicker is not linked into the host app");
  [module setValue:[^(id result) { onResult(result); } copy] forKey:@"pendingResolve"];
  [module setValue:options forKey:@"pendingOptions"];
  return module;
}

/// Calls cancelCompression once a batch is actually compressing. A cancel
/// reaches only batches already running, so firing it on a timer races the
/// capture's own start-up, which on a cold first test is slower than any fixed
/// delay worth waiting.
- (void)cancelOnceCompressing:(id<MediaPickerProbe>)module then:(nullable dispatch_block_t)then
{
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSMutableSet *live = [(id)module valueForKey:@"liveCompressions"];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30];
    while ([deadline timeIntervalSinceNow] > 0) {
      NSUInteger running;
      @synchronized (live) { running = live.count; }
      if (running > 0) break;
      usleep(10000);
    }
    [module cancelCompression:^(id r) {} reject:^(NSString *a, NSString *b, NSError *e) {}];
    if (then) then();
  });
}

- (UIImage *)imageOfSize:(CGSize)size
{
  UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
  format.scale = 1.0;
  UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
  return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
    // A gradient rather than a flat fill, so a JPEG of it cannot come out
    // suspiciously tiny and hide a broken encode.
    [[UIColor systemRedColor] setFill];
    [ctx fillRect:CGRectMake(0, 0, size.width, size.height)];
    [[UIColor systemBlueColor] setFill];
    [ctx fillRect:CGRectMake(0, 0, size.width / 2, size.height)];
  }];
}

/// Stands in for the recording UIImagePickerController hands over in
/// UIImagePickerControllerMediaURL: a real, playable QuickTime file so the
/// duration and track dimensions the asset builder reads are real too.
- (NSURL *)writeMovieOfSize:(CGSize)size frames:(NSInteger)frames fps:(int32_t)fps
{
  NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory()
      stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.mov", [NSUUID UUID].UUIDString]]];
  NSError *error = nil;
  AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:url fileType:AVFileTypeQuickTimeMovie error:&error];
  XCTAssertNil(error, @"could not create the movie writer");

  AVAssetWriterInput *input = [AVAssetWriterInput
      assetWriterInputWithMediaType:AVMediaTypeVideo
                     outputSettings:@{AVVideoCodecKey: AVVideoCodecTypeH264,
                                      AVVideoWidthKey: @(size.width),
                                      AVVideoHeightKey: @(size.height)}];
  input.expectsMediaDataInRealTime = NO;
  AVAssetWriterInputPixelBufferAdaptor *adaptor =
      [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:input
                                                            sourcePixelBufferAttributes:@{
          (NSString *)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA)}];
  [writer addInput:input];
  [writer startWriting];
  [writer startSessionAtSourceTime:kCMTimeZero];

  for (NSInteger i = 0; i < frames; i++) {
    while (!input.isReadyForMoreMediaData) { usleep(1000); }
    CVPixelBufferRef buffer = NULL;
    CVPixelBufferPoolCreatePixelBuffer(NULL, adaptor.pixelBufferPool, &buffer);
    CVPixelBufferLockBaseAddress(buffer, 0);
    // Textured frames that change between them, rather than a flat fill: H.264
    // encodes a flat frame down to almost nothing, which left the fixture too
    // small to exercise a byte budget at all.
    uint8_t *base = CVPixelBufferGetBaseAddress(buffer);
    size_t bytesPerRow = CVPixelBufferGetBytesPerRow(buffer);
    size_t height = CVPixelBufferGetHeight(buffer);
    size_t width = CVPixelBufferGetWidth(buffer);
    for (size_t y = 0; y < height; y++) {
      uint8_t *row = base + y * bytesPerRow;
      for (size_t x = 0; x < width; x++) {
        uint8_t ramp = (uint8_t)((x >> 3) + (y >> 3) + (size_t)i * 4);
        uint8_t blocks = (uint8_t)((((x >> 5) ^ (y >> 5)) & 1) ? 200 : 40);
        row[x * 4 + 0] = ramp;
        row[x * 4 + 1] = blocks;
        row[x * 4 + 2] = (uint8_t)(ramp / 2 + blocks / 2);
        row[x * 4 + 3] = 255;
      }
    }
    CVPixelBufferUnlockBaseAddress(buffer, 0);
    [adaptor appendPixelBuffer:buffer withPresentationTime:CMTimeMake(i, fps)];
    CVPixelBufferRelease(buffer);
  }

  [input markAsFinished];
  XCTestExpectation *written = [self expectationWithDescription:@"movie written"];
  [writer finishWritingWithCompletionHandler:^{ [written fulfill]; }];
  [self waitForExpectations:@[written] timeout:30];
  XCTAssertEqual(writer.status, AVAssetWriterStatusCompleted, @"movie fixture was not written");
  return url;
}

/// A phone's own clip: portrait by a transform, and with sound.
- (NSURL *)asRecordedByAPhone:(NSURL *)movie
{
  AVURLAsset *video = [AVURLAsset URLAssetWithURL:movie options:nil];
  AVAssetTrack *picture = [video tracksWithMediaType:AVMediaTypeVideo].firstObject;
  NSURL *tone = [self writeToneOfSeconds:CMTimeGetSeconds(video.duration)];
  AVURLAsset *audio = [AVURLAsset URLAssetWithURL:tone options:nil];
  CMTimeRange all = CMTimeRangeMake(kCMTimeZero, video.duration);

  AVMutableComposition *clip = [AVMutableComposition composition];
  AVMutableCompositionTrack *track = [clip addMutableTrackWithMediaType:AVMediaTypeVideo
                                                       preferredTrackID:kCMPersistentTrackID_Invalid];
  XCTAssertTrue([track insertTimeRange:all ofTrack:picture atTime:kCMTimeZero error:nil]);
  track.preferredTransform = CGAffineTransformMake(0, 1, -1, 0, picture.naturalSize.height, 0);
  XCTAssertTrue([[clip addMutableTrackWithMediaType:AVMediaTypeAudio preferredTrackID:kCMPersistentTrackID_Invalid]
      insertTimeRange:all ofTrack:[audio tracksWithMediaType:AVMediaTypeAudio].firstObject atTime:kCMTimeZero error:nil]);

  NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory()
      stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.mov", [NSUUID UUID].UUIDString]]];
  AVAssetExportSession *session = [AVAssetExportSession exportSessionWithAsset:clip
                                                                    presetName:AVAssetExportPresetPassthrough];
  session.outputURL = url;
  session.outputFileType = AVFileTypeQuickTimeMovie;
  XCTestExpectation *written = [self expectationWithDescription:@"clip written"];
  [session exportAsynchronouslyWithCompletionHandler:^{ [written fulfill]; }];
  [self waitForExpectations:@[written] timeout:30];
  XCTAssertEqual(session.status, AVAssetExportSessionStatusCompleted, @"%@", session.error);
  return url;
}

- (NSURL *)writeToneOfSeconds:(double)seconds
{
  NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory()
      stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.m4a", [NSUUID UUID].UUIDString]]];
  @autoreleasepool { // the file is only complete once it is let go of
    AVAudioFile *file = [[AVAudioFile alloc] initForWriting:url
                                                   settings:@{AVFormatIDKey: @(kAudioFormatMPEG4AAC),
                                                              AVSampleRateKey: @44100,
                                                              AVNumberOfChannelsKey: @1}
                                                      error:nil];
    AVAudioFrameCount frames = (AVAudioFrameCount)(44100 * (seconds + 0.5));
    AVAudioPCMBuffer *buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:file.processingFormat frameCapacity:frames];
    buffer.frameLength = frames;
    for (AVAudioFrameCount i = 0; i < frames; i++) {
      buffer.floatChannelData[0][i] = 0.4f * sinf(2 * (float)M_PI * 440 * i / 44100);
    }
    XCTAssertTrue([file writeFromBuffer:buffer error:nil]);
  }
  return url;
}

- (NSDictionary *)onlyAssetOf:(NSDictionary *)result
{
  XCTAssertNotNil(result, @"the capture never resolved");
  XCTAssertNil(result[@"errorCode"], @"capture failed: %@", result[@"errorMessage"]);
  XCTAssertEqualObjects(result[@"didCancel"], @NO);
  NSArray *assets = result[@"assets"];
  XCTAssertEqual(assets.count, 1u, @"expected exactly one captured asset");
  return assets.firstObject;
}

/// Every asset must name a file that is really on disk, with the size it claims.
- (void)assertFileBackedAsset:(NSDictionary *)asset
{
  NSString *uri = asset[@"uri"];
  XCTAssertTrue([uri hasPrefix:@"file://"], @"uri is not a file URL: %@", uri);
  NSString *path = [NSURL URLWithString:uri].path;
  XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:path], @"no file at %@", path);
  NSNumber *onDisk = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil][NSFileSize];
  XCTAssertGreaterThan(onDisk.longLongValue, 0, @"the captured file is empty");
  XCTAssertEqualObjects(asset[@"fileSize"], onDisk, @"reported fileSize does not match the file");
  XCTAssertEqualObjects(asset[@"fileName"], path.lastPathComponent);
}

- (NSDictionary *)captureWithOptions:(NSDictionary *)options info:(NSDictionary *)info
{
  __block NSDictionary *result = nil;
  XCTestExpectation *done = [self expectationWithDescription:@"capture resolved"];
  id<MediaPickerProbe> module = [self moduleWithOptions:options onResult:^(NSDictionary *r) {
    result = r;
    [done fulfill];
  }];
  [module imagePickerController:[UIImagePickerController new] didFinishPickingMediaWithInfo:info];
  [self waitForExpectations:@[done] timeout:60];
  return result;
}

#pragma mark - photo capture

- (void)testCapturedPhotoBecomesAJpegAsset
{
  NSDictionary *result = [self captureWithOptions:@{} info:@{
    UIImagePickerControllerMediaType: UTTypeImage.identifier,
    UIImagePickerControllerOriginalImage: [self imageOfSize:CGSizeMake(1200, 900)]}];

  NSDictionary *asset = [self onlyAssetOf:result];
  [self assertFileBackedAsset:asset];
  XCTAssertEqualObjects(asset[@"type"], @"image/jpeg");
  XCTAssertEqualObjects(asset[@"width"], @1200);
  XCTAssertEqualObjects(asset[@"height"], @900);
}

/// maxWidth/maxHeight/quality are applied by the shared image builder, so this
/// proves a capture goes through the same rules a gallery pick does.
- (void)testCapturedPhotoHonoursMaxWidthAndQuality
{
  NSDictionary *result = [self captureWithOptions:@{@"maxWidth": @400, @"maxHeight": @400, @"quality": @0.5}
                                             info:@{
    UIImagePickerControllerMediaType: UTTypeImage.identifier,
    UIImagePickerControllerOriginalImage: [self imageOfSize:CGSizeMake(1200, 900)]}];

  NSDictionary *asset = [self onlyAssetOf:result];
  [self assertFileBackedAsset:asset];
  // 1200x900 fitted inside 400x400 keeps the 4:3 ratio.
  XCTAssertEqualObjects(asset[@"width"], @400);
  XCTAssertEqualObjects(asset[@"height"], @300);
}

- (void)testCaptureWithNoImageReportsAnError
{
  NSDictionary *result = [self captureWithOptions:@{}
                                             info:@{UIImagePickerControllerMediaType: UTTypeImage.identifier}];
  XCTAssertEqualObjects(result[@"errorCode"], @"cannot_process_asset");
  XCTAssertEqualObjects(result[@"assets"], @[]);
}

#pragma mark - video capture

- (void)testCapturedVideoIsCopiedOutOfTheSystemTempFile
{
  NSURL *recording = [self writeMovieOfSize:CGSizeMake(320, 240) frames:30 fps:30];
  NSDictionary *result = [self captureWithOptions:@{} info:@{
    UIImagePickerControllerMediaType: UTTypeMovie.identifier,
    UIImagePickerControllerMediaURL: recording}];

  NSDictionary *asset = [self onlyAssetOf:result];
  [self assertFileBackedAsset:asset];
  // The camera records QuickTime; it comes back rewrapped as MP4.
  XCTAssertEqualObjects(asset[@"type"], @"video/mp4");
  XCTAssertTrue([asset[@"fileName"] hasSuffix:@".mp4"], @"the name must follow the bytes");
  XCTAssertEqualObjects(asset[@"width"], @320);
  XCTAssertEqualObjects(asset[@"height"], @240);
  XCTAssertEqualWithAccuracy([asset[@"duration"] doubleValue], 1000.0, 100.0,
                             @"duration should be reported in milliseconds");

  // The camera's own temp file is not ours to keep, so the asset must point at
  // a copy in the module's directory rather than back at the original.
  XCTAssertNotEqualObjects([NSURL URLWithString:asset[@"uri"]].path, recording.path);
  XCTAssertTrue([[NSURL URLWithString:asset[@"uri"]].path containsString:@"rn_media_picker"]);
}

- (void)testUnreadableRecordingReportsAnError
{
  NSDictionary *result = [self captureWithOptions:@{} info:@{
    UIImagePickerControllerMediaType: UTTypeMovie.identifier,
    UIImagePickerControllerMediaURL: [NSURL fileURLWithPath:@"/does/not/exist.mov"]}];
  XCTAssertEqualObjects(result[@"errorCode"], @"cannot_process_asset");
}

#pragma mark - capture then crop

/// cropping:YES must not write the capture straight out; it has to reach the
/// cropper, and the image the cropper returns is what gets reported.
- (void)testCapturedPhotoIsHandedToTheCropper
{
  __block NSDictionary *result = nil;
  XCTestExpectation *done = [self expectationWithDescription:@"crop resolved"];
  NSDictionary *options = @{@"cropping": @YES, @"cropWidth": @800, @"cropHeight": @800};
  id<MediaPickerProbe> module = [self moduleWithOptions:options onResult:^(NSDictionary *r) {
    result = r;
    [done fulfill];
  }];

  [module imagePickerController:[UIImagePickerController new] didFinishPickingMediaWithInfo:@{
    UIImagePickerControllerMediaType: UTTypeImage.identifier,
    UIImagePickerControllerOriginalImage: [self imageOfSize:CGSizeMake(1200, 900)]}];

  // pendingCropAsset is created on the main queue as the cropper is presented,
  // so its arrival is the signal that the capture took the crop branch.
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:20];
  while ([(id)module valueForKey:@"pendingCropAsset"] == nil && [deadline timeIntervalSinceNow] > 0) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
  }
  XCTAssertNotNil([(id)module valueForKey:@"pendingCropAsset"], @"the capture never reached the cropper");
  XCTAssertNil(result, @"the promise resolved without waiting for the crop");

  [module cropViewController:[UIViewController new]
              didCropToImage:[self imageOfSize:CGSizeMake(600, 600)]
                    withRect:CGRectMake(100, 50, 600, 600)
                       angle:0];

  [self waitForExpectations:@[done] timeout:60];
  NSDictionary *asset = [self onlyAssetOf:result];
  [self assertFileBackedAsset:asset];
  XCTAssertEqualObjects(asset[@"type"], @"image/jpeg");
  // An aspect-locked crop resizes to exactly cropWidth x cropHeight, matching Android.
  XCTAssertEqualObjects(asset[@"width"], @800);
  XCTAssertEqualObjects(asset[@"height"], @800);
  XCTAssertEqualObjects(asset[@"cropRect"], (@{@"x": @100, @"y": @50, @"width": @600, @"height": @600}));
}

/// The delegate dismisses the picker and the in-memory photo reaches the
/// cropper while that dismissal is still animating. UIKit drops a presentation
/// made then, so this presents a real picker first and checks the cropper is
/// actually on screen afterwards, not only that the crop branch was taken.
- (void)testCropperAppearsAfterThePickerFinishesDismissing
{
  UIWindowScene *scene = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject;
  UIViewController *root = scene.keyWindow.rootViewController;
  XCTAssertNotNil(root, @"the host app has no root view controller");
  // Present over whatever is already up (a red box when Metro is not running).
  while (root.presentedViewController != nil) root = root.presentedViewController;

  UIImagePickerController *picker = [UIImagePickerController new];
  // The camera covers the screen, so its dismissal also puts the presenter back in the window.
  picker.modalPresentationStyle = UIModalPresentationFullScreen;
  XCTestExpectation *shown = [self expectationWithDescription:@"picker presented"];
  [root presentViewController:picker animated:YES completion:^{ [shown fulfill]; }];
  [self waitForExpectations:@[shown] timeout:10];

  __block NSDictionary *result = nil;
  XCTestExpectation *done = [self expectationWithDescription:@"crop resolved"];
  id<MediaPickerProbe> module = [self moduleWithOptions:@{@"cropping": @YES} onResult:^(NSDictionary *r) {
    result = r;
    [done fulfill];
  }];
  [module imagePickerController:picker didFinishPickingMediaWithInfo:@{
    UIImagePickerControllerMediaType: UTTypeImage.identifier,
    UIImagePickerControllerOriginalImage: [self imageOfSize:CGSizeMake(1200, 900)]}];

  Class cropperClass = NSClassFromString(@"TOCropViewController");
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10];
  while (![root.presentedViewController isKindOfClass:cropperClass] && [deadline timeIntervalSinceNow] > 0) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
  }
  UIViewController *cropper = root.presentedViewController;
  XCTAssertTrue([cropper isKindOfClass:cropperClass], @"the cropper was dropped during the picker's dismissal");
  if (![cropper isKindOfClass:cropperClass]) return;

  [module cropViewController:cropper
              didCropToImage:[self imageOfSize:CGSizeMake(600, 600)]
                    withRect:CGRectMake(0, 0, 600, 600)
                       angle:0];
  [self waitForExpectations:@[done] timeout:60];
  [self assertFileBackedAsset:[self onlyAssetOf:result]];

  deadline = [NSDate dateWithTimeIntervalSinceNow:5];
  while (root.presentedViewController != nil && [deadline timeIntervalSinceNow] > 0) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
  }
}

/// A sheet that opened the cropper must still have its content once the cropper
/// closes. The cropper's own transition took the sheet's view with it (#4),
/// while the sheet stayed presented and the promise resolved as usual.
- (void)testASheetKeepsItsContentAfterTheCropperCloses
{
  UIWindowScene *scene = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject;
  UIViewController *root = scene.keyWindow.rootViewController;
  XCTAssertNotNil(root, @"the host app has no root view controller");
  while (root.presentedViewController != nil) root = root.presentedViewController;

  UIViewController *sheet = [UIViewController new];
  sheet.modalPresentationStyle = UIModalPresentationPageSheet;
  XCTestExpectation *shown = [self expectationWithDescription:@"sheet presented"];
  [root presentViewController:sheet animated:NO completion:^{ [shown fulfill]; }];
  [self waitForExpectations:@[shown] timeout:10];

  XCTestExpectation *done = [self expectationWithDescription:@"crop resolved"];
  id<MediaPickerProbe> module = [self moduleWithOptions:@{@"cropping": @YES} onResult:^(NSDictionary *r) {
    [done fulfill];
  }];
  [module imagePickerController:[UIImagePickerController new] didFinishPickingMediaWithInfo:@{
    UIImagePickerControllerMediaType: UTTypeImage.identifier,
    UIImagePickerControllerOriginalImage: [self imageOfSize:CGSizeMake(1200, 900)]}];

  // A cropper that is still animating in cannot be dismissed, so wait for that to end too.
  Class cropperClass = NSClassFromString(@"TOCropViewController");
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10];
  while ((![sheet.presentedViewController isKindOfClass:cropperClass] || sheet.presentedViewController.isBeingPresented)
         && [deadline timeIntervalSinceNow] > 0) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
  }
  UIViewController *cropper = sheet.presentedViewController;
  XCTAssertTrue([cropper isKindOfClass:cropperClass], @"the cropper never opened over the sheet");
  if (![cropper isKindOfClass:cropperClass]) return;

  [module cropViewController:cropper
              didCropToImage:[self imageOfSize:CGSizeMake(600, 600)]
                    withRect:CGRectMake(0, 0, 600, 600)
                       angle:0];
  [self waitForExpectations:@[done] timeout:60];

  deadline = [NSDate dateWithTimeIntervalSinceNow:10];
  while (sheet.presentedViewController != nil && [deadline timeIntervalSinceNow] > 0) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
  }
  XCTAssertNil(sheet.presentedViewController, @"the cropper never closed");
  XCTAssertEqual(root.presentedViewController, sheet, @"the sheet closed with the cropper");
  XCTAssertNotNil(sheet.view.window, @"the sheet was left blank");

  XCTestExpectation *closed = [self expectationWithDescription:@"sheet closed"];
  [root dismissViewControllerAnimated:NO completion:^{ [closed fulfill]; }];
  [self waitForExpectations:@[closed] timeout:10];
}

#pragma mark - screens closed by the app

/// Waits for the module to put a screen over `presenter` and finish animating it in.
- (UIViewController *)screenOver:(UIViewController *)presenter
{
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10];
  while ((presenter.presentedViewController == nil || presenter.presentedViewController.isBeingPresented)
         && [deadline timeIntervalSinceNow] > 0) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
  }
  return presenter.presentedViewController;
}

/// Each test leaves the app as it found it: a screen that is still closing would
/// become the next test's presenter.
- (void)waitUntilNothingIsOver:(UIViewController *)presenter
{
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10];
  while (presenter.presentedViewController != nil && [deadline timeIntervalSinceNow] > 0) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
  }
  XCTAssertNil(presenter.presentedViewController, @"a screen was left open");
}

- (UIViewController *)topViewController
{
  UIWindowScene *scene = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject;
  UIViewController *top = scene.keyWindow.rootViewController;
  while (top.presentedViewController != nil) top = top.presentedViewController;
  return top;
}

/// Closing the screen under the gallery or the cropper takes it away without a
/// word to any delegate. The call has to resolve as a cancel all the same, and
/// leave the module free for the next one (#8).
- (void)testClosingTheScreenUnderneathIsACancel
{
  self.continueAfterFailure = NO;
  NSString *photo = [NSTemporaryDirectory() stringByAppendingPathComponent:@"underneath.jpg"];
  [UIImageJPEGRepresentation([self imageOfSize:CGSizeMake(800, 600)], 0.9) writeToFile:photo atomically:YES];
  UIViewController *root = [self topViewController];
  id<MediaPickerProbe> module = [[NSClassFromString(@"MediaPicker") alloc] init];
  void (^reject)(NSString *, NSString *, NSError *) = ^(NSString *a, NSString *b, NSError *e) {};

  // Twice each: the second round only opens if the first one freed the module.
  for (NSString *screen in @[@"gallery", @"cropper", @"gallery", @"cropper"]) {
    UIViewController *sheet = [UIViewController new];
    sheet.modalPresentationStyle = UIModalPresentationPageSheet;
    XCTestExpectation *shown = [self expectationWithDescription:@"sheet presented"];
    [root presentViewController:sheet animated:NO completion:^{ [shown fulfill]; }];
    [self waitForExpectations:@[shown] timeout:10];

    __block NSDictionary *result = nil;
    XCTestExpectation *done = [self expectationWithDescription:@"call resolved"];
    void (^resolve)(id) = ^(id r) { result = r; [done fulfill]; };
    if ([screen isEqualToString:@"gallery"]) {
      [module pickMedia:@{@"mediaType": @"photo", @"selectionLimit": @1} resolve:resolve reject:reject];
    } else {
      [module cropImage:@{@"path": photo} resolve:resolve reject:reject];
    }
    // The pool lets go of the screen, which the module has to see being freed.
    @autoreleasepool {
      XCTAssertNotNil([self screenOver:sheet], @"the %@ never opened: %@", screen, result);
    }
    XCTAssertNil(result, @"the %@ resolved while it was still open", screen);

    [root dismissViewControllerAnimated:YES completion:nil];
    [self waitForExpectations:@[done] timeout:10];
    XCTAssertEqualObjects(result[@"didCancel"], @YES, @"%@: %@", screen, result);
    XCTAssertNil(result[@"errorCode"]);
    [self waitUntilNothingIsOver:root];
  }
}

/// A screen that reported its outcome is freed while the files are still being
/// processed. That is not a cancel: the asset still has to come back.
- (void)testAScreenThatReportedIsNotACancelOnceItIsGone
{
  NSURL *recording = [self writeMovieOfSize:CGSizeMake(1280, 720) frames:300 fps:30];
  unsigned long long src =
      [[[NSFileManager defaultManager] attributesOfItemAtPath:recording.path error:nil] fileSize];
  UIViewController *root = [self topViewController];
  id<MediaPickerProbe> module = [[NSClassFromString(@"MediaPicker") alloc] init];

  __block NSDictionary *result = nil;
  __block __weak UIViewController *shown = nil;
  __block BOOL goneFirst = NO;
  XCTestExpectation *done = [self expectationWithDescription:@"call resolved"];
  [module pickMedia:@{@"mediaType": @"video", @"selectionLimit": @1, @"maxVideoFileSize": @(src / 4)}
            resolve:^(id r) { result = r; goneFirst = shown == nil; [done fulfill]; }
             reject:^(NSString *a, NSString *b, NSError *e) {}];

  // A PHPickerResult cannot be made by hand, so the clip arrives through the
  // camera's delegate method. Both close the screen and process the file alike.
  @autoreleasepool {
    UIViewController *gallery = [self screenOver:root];
    XCTAssertNotNil(gallery, @"the gallery never opened");
    shown = gallery;
    // Closes it at once, long before the clip is compressed.
    [UIView setAnimationsEnabled:NO];
    [module imagePickerController:(UIImagePickerController *)gallery didFinishPickingMediaWithInfo:@{
      UIImagePickerControllerMediaType: UTTypeMovie.identifier,
      UIImagePickerControllerMediaURL: recording}];
  }
  [self waitForExpectations:@[done] timeout:120];
  [UIView setAnimationsEnabled:YES];
  [self assertFileBackedAsset:[self onlyAssetOf:result]];
  XCTAssertTrue(goneFirst, @"the call resolved before the gallery was freed, so this proved nothing");
  [self waitUntilNothingIsOver:root];
}

#pragma mark - compression

/// The point of a byte budget is that the file really is under it, so these
/// measure the file on disk rather than trusting the reported size.
- (unsigned long long)sizeOfAsset:(NSDictionary *)asset
{
  NSString *path = [NSURL URLWithString:asset[@"uri"]].path;
  return [[[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil] fileSize];
}

- (void)testMaxImageFileSizeIsActuallyMet
{
  const unsigned long long budget = 40 * 1024;
  // Encoded at full quality this is far bigger than the budget, so hitting it
  // proves the quality search ran rather than the source just being small.
  NSDictionary *result = [self captureWithOptions:@{@"maxImageFileSize": @(budget)} info:@{
    UIImagePickerControllerMediaType: UTTypeImage.identifier,
    UIImagePickerControllerOriginalImage: [self imageOfSize:CGSizeMake(3000, 2000)]}];

  NSDictionary *asset = [self onlyAssetOf:result];
  [self assertFileBackedAsset:asset];
  XCTAssertLessThanOrEqual([self sizeOfAsset:asset], budget, @"the image is over maxImageFileSize");
  XCTAssertEqualObjects(asset[@"type"], @"image/jpeg");
  // Still a real decodable image, not a truncated file that merely fits.
  XCTAssertGreaterThan([asset[@"width"] intValue], 0);
  XCTAssertNotNil([UIImage imageWithContentsOfFile:[NSURL URLWithString:asset[@"uri"]].path]);
}

/// Quality is spent before pixels are, so a budget this size should be reached
/// without the frame having to shrink at all.
- (void)testMaxImageFileSizeKeepsResolutionWhenQualityAloneSuffices
{
  NSDictionary *result = [self captureWithOptions:@{@"maxImageFileSize": @(200 * 1024)} info:@{
    UIImagePickerControllerMediaType: UTTypeImage.identifier,
    UIImagePickerControllerOriginalImage: [self imageOfSize:CGSizeMake(1200, 900)]}];

  NSDictionary *asset = [self onlyAssetOf:result];
  XCTAssertLessThanOrEqual([self sizeOfAsset:asset], 200u * 1024u);
  XCTAssertEqualObjects(asset[@"width"], @1200);
  XCTAssertEqualObjects(asset[@"height"], @900);
}

- (void)testImageAlreadyUnderBudgetIsLeftAlone
{
  NSDictionary *result = [self captureWithOptions:@{@"maxImageFileSize": @(8 * 1024 * 1024)} info:@{
    UIImagePickerControllerMediaType: UTTypeImage.identifier,
    UIImagePickerControllerOriginalImage: [self imageOfSize:CGSizeMake(1200, 900)]}];

  NSDictionary *asset = [self onlyAssetOf:result];
  [self assertFileBackedAsset:asset];
  XCTAssertEqualObjects(asset[@"width"], @1200, @"an under-budget image should not be downscaled");
  XCTAssertEqualObjects(asset[@"height"], @900);
}

/// A long transcode is the one thing a user may want to back out of, so it has
/// to stop promptly and hand back something usable rather than an error.
- (void)testCancellingMidTranscodeReturnsTheOriginal
{
  NSURL *recording = [self writeMovieOfSize:CGSizeMake(1280, 720) frames:300 fps:30];
  unsigned long long src =
      [[[NSFileManager defaultManager] attributesOfItemAtPath:recording.path error:nil] fileSize];

  __block NSDictionary *result = nil;
  XCTestExpectation *done = [self expectationWithDescription:@"capture resolved"];
  id<MediaPickerProbe> module = [self moduleWithOptions:@{@"maxVideoFileSize": @(src / 4)}
                                               onResult:^(NSDictionary *r) {
    result = r;
    [done fulfill];
  }];

  [self cancelOnceCompressing:module then:nil];

  [module imagePickerController:[UIImagePickerController new] didFinishPickingMediaWithInfo:@{
    UIImagePickerControllerMediaType: UTTypeMovie.identifier,
    UIImagePickerControllerMediaURL: recording}];
  [self waitForExpectations:@[done] timeout:120];

  NSDictionary *asset = [self onlyAssetOf:result];
  [self assertFileBackedAsset:asset];
  XCTAssertEqualObjects(asset[@"compressionSkipped"], @"cancelled",
                        @"a cancel must say why the file is still over budget");
  // Rewrapping as MP4 changes only the container, so the size barely moves and
  // the frame keeps the size a transcode to a quarter of the bytes would not.
  XCTAssertEqualWithAccuracy([asset[@"fileSize"] doubleValue], (double)src, src * 0.05,
                             @"cancel should hand back the original");
  XCTAssertEqualObjects(asset[@"width"], @1280);
  XCTAssertEqualObjects(asset[@"type"], @"video/mp4");
}

/// A call turned away as busy is not a new batch, so it must not wipe out a
/// cancel the user just asked for on the batch that is running.
- (void)testABusyCallDoesNotUndoACancel
{
  NSURL *recording = [self writeMovieOfSize:CGSizeMake(1280, 720) frames:300 fps:30];
  unsigned long long src =
      [[[NSFileManager defaultManager] attributesOfItemAtPath:recording.path error:nil] fileSize];

  __block NSDictionary *result = nil;
  __block NSDictionary *busy = nil;
  XCTestExpectation *done = [self expectationWithDescription:@"capture resolved"];
  XCTestExpectation *turnedAway = [self expectationWithDescription:@"busy call resolved"];
  id<MediaPickerProbe> module = [self moduleWithOptions:@{@"maxVideoFileSize": @(src / 4)}
                                               onResult:^(NSDictionary *r) {
    result = r;
    [done fulfill];
  }];

  [self cancelOnceCompressing:module then:^{
    [module pickMedia:@{} resolve:^(id r) {
      busy = r;
      [turnedAway fulfill];
    } reject:^(NSString *a, NSString *b, NSError *e) {}];
  }];

  [module imagePickerController:[UIImagePickerController new] didFinishPickingMediaWithInfo:@{
    UIImagePickerControllerMediaType: UTTypeMovie.identifier,
    UIImagePickerControllerMediaURL: recording}];
  [self waitForExpectations:@[done, turnedAway] timeout:120];

  XCTAssertEqualObjects(busy[@"errorCode"], @"picker_busy");
  NSDictionary *asset = [self onlyAssetOf:result];
  XCTAssertEqualObjects(asset[@"compressionSkipped"], @"cancelled",
                        @"the busy call cleared the cancel and the transcode ran to the end");
}

/// The point of the floor: a file that IS over its budget is still skipped,
/// because transcoding a whole clip to shave a little off is not worth it.
- (void)testFileOverBudgetButUnderTheFloorIsSkipped
{
  NSURL *recording = [self writeMovieOfSize:CGSizeMake(1280, 720) frames:90 fps:30];
  unsigned long long src =
      [[[NSFileManager defaultManager] attributesOfItemAtPath:recording.path error:nil] fileSize];

  NSDictionary *result = [self captureWithOptions:@{
    @"maxVideoFileSize": @(src / 2),              // genuinely over budget
    @"minimumFileSizeForCompress": @(src * 2),    // but under the floor
  } info:@{
    UIImagePickerControllerMediaType: UTTypeMovie.identifier,
    UIImagePickerControllerMediaURL: recording}];

  NSDictionary *asset = [self onlyAssetOf:result];
  [self assertFileBackedAsset:asset];
  XCTAssertEqualWithAccuracy([asset[@"fileSize"] doubleValue], (double)src, src * 0.05,
                             @"the floor should have skipped the transcode");
  XCTAssertEqualObjects(asset[@"width"], @1280);
  XCTAssertGreaterThan([asset[@"fileSize"] unsignedLongLongValue], src / 2,
                       @"this only means anything if it was over budget");
  XCTAssertEqualObjects(asset[@"compressionSkipped"], @"below_minimum",
                        @"the caller has to be told why this file is over budget");
  XCTAssertEqualObjects(asset[@"type"], @"video/mp4");
}

/// A floor below the file must not stop real work happening.
- (void)testFloorBelowTheFileDoesNotBlockCompression
{
  const unsigned long long budget = 40 * 1024;
  NSDictionary *result = [self captureWithOptions:@{
    @"maxImageFileSize": @(budget),
    @"minimumFileSizeForCompress": @1024,
  } info:@{
    UIImagePickerControllerMediaType: UTTypeImage.identifier,
    UIImagePickerControllerOriginalImage: [self imageOfSize:CGSizeMake(3000, 2000)]}];

  NSDictionary *asset = [self onlyAssetOf:result];
  XCTAssertLessThanOrEqual([self sizeOfAsset:asset], budget,
                           @"the floor wrongly skipped a file it should have compressed");
  XCTAssertNil(asset[@"compressionSkipped"],
               @"a file that met its budget must not be reported as skipped");
}

- (void)testUnreachableImageBudgetReportsCompressFailed
{
  // 200 bytes is below what a JPEG header costs, so even the 64px floor cannot
  // reach it -- the call must say so rather than hand back an oversized file.
  NSDictionary *result = [self captureWithOptions:@{@"maxImageFileSize": @200} info:@{
    UIImagePickerControllerMediaType: UTTypeImage.identifier,
    UIImagePickerControllerOriginalImage: [self imageOfSize:CGSizeMake(3000, 2000)]}];

  XCTAssertEqualObjects(result[@"errorCode"], @"compress_failed");
  XCTAssertEqualObjects(result[@"assets"], @[]);
}

/// The real AVAssetReader/AVAssetWriter transcode, end to end.
- (void)testMaxVideoFileSizeIsActuallyMet
{
  NSURL *recording = [self writeMovieOfSize:CGSizeMake(1280, 720) frames:90 fps:30];
  unsigned long long before =
      [[[NSFileManager defaultManager] attributesOfItemAtPath:recording.path error:nil] fileSize];
  const unsigned long long budget = 60 * 1024;
  XCTAssertGreaterThan(before, budget, @"the fixture is already under budget, so this proves nothing");
  NSLog(@"RESULT[video-compress]: fixture %llu bytes, budget %llu bytes", before, budget);

  NSDictionary *result = [self captureWithOptions:@{@"maxVideoFileSize": @(budget)} info:@{
    UIImagePickerControllerMediaType: UTTypeMovie.identifier,
    UIImagePickerControllerMediaURL: recording}];

  NSDictionary *asset = [self onlyAssetOf:result];
  [self assertFileBackedAsset:asset];
  NSLog(@"RESULT[video-compress]: produced %llu bytes", [self sizeOfAsset:asset]);
  XCTAssertLessThanOrEqual([self sizeOfAsset:asset], budget, @"the video is over maxVideoFileSize");
  XCTAssertEqualObjects(asset[@"type"], @"video/mp4", @"a transcode should be reported as MP4");
  XCTAssertTrue([asset[@"fileName"] hasSuffix:@".mp4"], @"the name must follow the bytes");

  // Still a playable movie of the same clip, not a truncated one that just fits.
  AVURLAsset *out = [AVURLAsset URLAssetWithURL:[NSURL URLWithString:asset[@"uri"]] options:nil];
  XCTAssertEqual([out tracksWithMediaType:AVMediaTypeVideo].count, 1u, @"no video track survived");
  XCTAssertEqualWithAccuracy(CMTimeGetSeconds(out.duration), 3.0, 0.5,
                             @"the clip was truncated instead of compressed");
  XCTAssertGreaterThan([asset[@"width"] intValue], 0);
}

- (void)testAPortraitClipWithSoundStaysPortraitAndKeepsItsSound
{
  NSURL *recording = [self asRecordedByAPhone:[self writeMovieOfSize:CGSizeMake(1280, 720) frames:90 fps:30]];
  unsigned long long src =
      [[[NSFileManager defaultManager] attributesOfItemAtPath:recording.path error:nil] fileSize];

  // Rewrapped as it is, and transcoded: both have to keep the two.
  for (NSNumber *budget in @[@0, @(src / 4)]) {
    NSDictionary *asset = [self onlyAssetOf:[self captureWithOptions:@{@"maxVideoFileSize": budget} info:@{
      UIImagePickerControllerMediaType: UTTypeMovie.identifier,
      UIImagePickerControllerMediaURL: recording}]];

    [self assertFileBackedAsset:asset];
    if (budget.intValue > 0) XCTAssertLessThanOrEqual([self sizeOfAsset:asset], budget.unsignedLongLongValue);
    XCTAssertLessThan([asset[@"width"] doubleValue], [asset[@"height"] doubleValue], @"no longer portrait");
    AVURLAsset *out = [AVURLAsset URLAssetWithURL:[NSURL URLWithString:asset[@"uri"]] options:nil];
    XCTAssertEqual([out tracksWithMediaType:AVMediaTypeAudio].count, 1u, @"the sound was lost");
    XCTAssertEqualWithAccuracy(CMTimeGetSeconds(out.duration), 3.0, 0.5, @"the clip was truncated");
  }
}

- (void)testVideoAlreadyUnderBudgetIsLeftAlone
{
  NSURL *recording = [self writeMovieOfSize:CGSizeMake(320, 240) frames:30 fps:30];
  NSDictionary *result = [self captureWithOptions:@{@"maxVideoFileSize": @(50 * 1024 * 1024)} info:@{
    UIImagePickerControllerMediaType: UTTypeMovie.identifier,
    UIImagePickerControllerMediaURL: recording}];

  NSDictionary *asset = [self onlyAssetOf:result];
  [self assertFileBackedAsset:asset];
  // Not transcoded, only rewrapped: same frame, MP4 container.
  XCTAssertEqualObjects(asset[@"type"], @"video/mp4");
  XCTAssertEqualObjects(asset[@"width"], @320);
}

/// Compression runs after the crop, so the budget has to cover the cropped
/// result rather than the larger frame it came from.
- (void)testCropThenCompressMeetsTheBudget
{
  const unsigned long long budget = 30 * 1024;
  __block NSDictionary *result = nil;
  XCTestExpectation *done = [self expectationWithDescription:@"crop resolved"];
  NSDictionary *options = @{@"cropping": @YES,
                            @"cropWidth": @1500,
                            @"cropHeight": @1500,
                            @"maxImageFileSize": @(budget)};
  id<MediaPickerProbe> module = [self moduleWithOptions:options onResult:^(NSDictionary *r) {
    result = r;
    [done fulfill];
  }];

  [module imagePickerController:[UIImagePickerController new] didFinishPickingMediaWithInfo:@{
    UIImagePickerControllerMediaType: UTTypeImage.identifier,
    UIImagePickerControllerOriginalImage: [self imageOfSize:CGSizeMake(3000, 2000)]}];

  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:20];
  while ([(id)module valueForKey:@"pendingCropAsset"] == nil && [deadline timeIntervalSinceNow] > 0) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
  }
  [module cropViewController:[UIViewController new]
              didCropToImage:[self imageOfSize:CGSizeMake(2000, 2000)]
                    withRect:CGRectMake(0, 0, 2000, 2000)
                       angle:0];

  [self waitForExpectations:@[done] timeout:60];
  NSDictionary *asset = [self onlyAssetOf:result];
  [self assertFileBackedAsset:asset];
  XCTAssertLessThanOrEqual([self sizeOfAsset:asset], budget, @"the cropped image is over budget");
  XCTAssertEqualObjects(asset[@"cropRect"][@"width"], @2000, @"the crop rect must survive compression");
}

#pragma mark - the call slot

/// Two JS calls racing for the picker: exactly one may hold it, or a second
/// call's options would overwrite the first one's while it is still open.
- (void)testExactlyOneOfManySimultaneousCallsGetsTheSlot
{
  for (NSInteger round = 0; round < 200; round++) {
    id<MediaPickerProbe> module = [[NSClassFromString(@"MediaPicker") alloc] init];
    __block NSInteger winners = 0;
    dispatch_group_t group = dispatch_group_create();
    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    for (NSInteger caller = 0; caller < 8; caller++) {
      dispatch_group_async(group, queue, ^{
        if ([module claim:^(id r) {} options:@{}]) {
          @synchronized (self) { winners++; }
        }
      });
    }
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    XCTAssertEqual(winners, 1);
  }
}

#pragma mark - temp files

- (void)cleanTempFile:(NSString *)path
{
  id<MediaPickerProbe> module = [[NSClassFromString(@"MediaPicker") alloc] init];
  [module cleanTempFiles:path resolve:^(id r) {} reject:^(NSString *a, NSString *b, NSError *e) {}];
}

- (NSString *)writeFileAt:(NSString *)path
{
  [[NSFileManager defaultManager] createDirectoryAtPath:path.stringByDeletingLastPathComponent
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
  XCTAssertTrue([@"x" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]);
  return path;
}

- (void)testCleaningOneTempFileDeletesIt
{
  NSString *ours = [self writeFileAt:[NSTemporaryDirectory()
      stringByAppendingPathComponent:@"rn_media_picker/ours.jpg"]];

  [self cleanTempFile:[@"file://" stringByAppendingString:ours]];

  XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:ours]);
}

- (void)testAPathThatClimbsOutOfTheTempDirIsLeftAlone
{
  NSString *victim = [self writeFileAt:[NSTemporaryDirectory()
      stringByAppendingPathComponent:@"keep-me.txt"]];

  [self cleanTempFile:[NSTemporaryDirectory()
      stringByAppendingPathComponent:@"rn_media_picker/../keep-me.txt"]];

  XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:victim]);
  [[NSFileManager defaultManager] removeItemAtPath:victim error:nil];
}

- (void)testASiblingDirectoryWithTheSamePrefixIsLeftAlone
{
  NSString *victim = [self writeFileAt:[NSTemporaryDirectory()
      stringByAppendingPathComponent:@"rn_media_picker2/keep-me.txt"]];

  [self cleanTempFile:victim];

  XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:victim]);
  [[NSFileManager defaultManager] removeItemAtPath:victim.stringByDeletingLastPathComponent error:nil];
}

#pragma mark - crop sizing

- (Class<MPKCropperProbe>)cropper
{
  Class cropper = NSClassFromString(@"MPKCropper");
  XCTAssertNotNil(cropper, @"MPKCropper is not linked into the host app");
  return cropper;
}

/// An aspect-locked crop with a size is resized to exactly that size, as on
/// Android, whatever the crop the user drew.
- (void)testALockedCropIsResizedExactly
{
  UIImage *out = [[self cropper] outputForCrop:[self imageOfSize:CGSizeMake(2000, 1000)]
                                       options:@{@"cropWidth": @500, @"cropHeight": @500}];
  XCTAssertEqual(out.size.width * out.scale, 500);
  XCTAssertEqual(out.size.height * out.scale, 500);
}

/// A free-style crop fits inside the size instead, so it is never stretched.
- (void)testAFreeStyleCropFitsInsideWithoutStretching
{
  UIImage *out = [[self cropper] outputForCrop:[self imageOfSize:CGSizeMake(2000, 1000)]
                                       options:@{@"cropWidth": @500, @"cropHeight": @500,
                                                 @"freeStyleCropEnabled": @YES}];
  XCTAssertEqual(out.size.width * out.scale, 500);
  XCTAssertEqual(out.size.height * out.scale, 250);
}

- (void)testACropWithoutASizeIsLeftAtTheSizeDrawn
{
  UIImage *image = [self imageOfSize:CGSizeMake(640, 480)];
  XCTAssertEqual([[self cropper] outputForCrop:image options:@{}], image);
}

/// The crop screen measures on the photo as the user turned it. What is reported
/// is where the crop sits on the photo they picked.
- (void)testTheCropRectOfATurnedPhotoIsMeasuredOnTheSource
{
  CGSize photo = CGSizeMake(400, 200);
  // Turned either way the photo is 200 x 400, and this is the top quarter of it.
  CGRect top = CGRectMake(0, 0, 200, 100);

  CGRect right = [[self cropper] rect:top onPhotoOfSize:photo turnedBy:90];
  CGRect left = [[self cropper] rect:top onPhotoOfSize:photo turnedBy:-90];
  CGRect around = [[self cropper] rect:CGRectMake(0, 0, 100, 50) onPhotoOfSize:photo turnedBy:-180];

  XCTAssertTrue(CGRectEqualToRect(right, CGRectMake(0, 0, 100, 200)), @"%@", NSStringFromCGRect(right));
  XCTAssertTrue(CGRectEqualToRect(left, CGRectMake(300, 0, 100, 200)), @"%@", NSStringFromCGRect(left));
  XCTAssertTrue(CGRectEqualToRect(around, CGRectMake(300, 150, 100, 50)), @"%@", NSStringFromCGRect(around));
}

#pragma mark - image processing

- (NSString *)writePNGOfSize:(CGSize)size
{
  NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
      [NSString stringWithFormat:@"rn_media_picker/%@.png", [NSUUID UUID].UUIDString]];
  [[NSFileManager defaultManager] createDirectoryAtPath:path.stringByDeletingLastPathComponent
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
  XCTAssertTrue([UIImagePNGRepresentation([self imageOfSize:size]) writeToFile:path atomically:YES]);
  return path;
}

- (void)testAPngIsReencodedAsJpegByDefault
{
  Class<MPKImageProcessingProbe> processing = NSClassFromString(@"MPKImageProcessing");
  NSString *png = [self writePNGOfSize:CGSizeMake(300, 200)];
  NSString *mime = @"image/png";

  NSString *out = [processing processImageAtPath:png options:@{} mime:&mime];

  XCTAssertEqualObjects(out.pathExtension, @"jpg");
  XCTAssertEqualObjects(mime, @"image/jpeg");
  XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:png],
                 @"the replaced PNG was left behind");
}

- (void)testAPngIsLeftAloneWhenForceJpgIsOff
{
  Class<MPKImageProcessingProbe> processing = NSClassFromString(@"MPKImageProcessing");
  NSString *png = [self writePNGOfSize:CGSizeMake(300, 200)];
  NSString *mime = @"image/png";

  NSString *out = [processing processImageAtPath:png options:@{@"forceJpg": @NO} mime:&mime];

  XCTAssertEqualObjects(out, png);
  XCTAssertEqualObjects(mime, @"image/png");
}

#pragma mark - gallery picks

/// What the photo library hands the picker: a file it is told the type of.
- (StubPick *)pickOf:(NSString *)path
{
  StubPick *pick = [StubPick new];
  pick.itemProvider = [[NSItemProvider alloc] initWithContentsOfURL:[NSURL fileURLWithPath:path]];
  pick.assetIdentifier = [@"asset-" stringByAppendingString:path.lastPathComponent];
  return pick;
}

- (NSDictionary *)pick:(NSArray<NSString *> *)paths options:(NSDictionary *)options
{
  __block NSDictionary *result = nil;
  XCTestExpectation *done = [self expectationWithDescription:@"pick resolved"];
  id<MediaPickerProbe> module = [self moduleWithOptions:options onResult:^(NSDictionary *r) {
    result = r;
    [done fulfill];
  }];
  NSMutableArray *picks = [NSMutableArray array];
  for (NSString *path in paths) [picks addObject:[self pickOf:path]];
  [module picker:[UIViewController new] didFinishPicking:picks];
  [self waitForExpectations:@[done] timeout:60];
  return result;
}

/// Picks one photo with cropping on, waits for the crop screen, and returns the
/// module so the test can answer it.
- (id<MediaPickerProbe>)pickForCropping:(NSString *)path
                                options:(NSDictionary *)options
                               onResult:(void (^)(NSDictionary *))onResult
{
  NSMutableDictionary *cropping = [@{@"cropping": @YES} mutableCopy];
  [cropping addEntriesFromDictionary:options];
  id<MediaPickerProbe> module = [self moduleWithOptions:cropping onResult:onResult];
  [module picker:[UIViewController new] didFinishPicking:@[[self pickOf:path]]];
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:20];
  while ([(id)module valueForKey:@"pendingCropAsset"] == nil && [deadline timeIntervalSinceNow] > 0) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
  }
  XCTAssertNotNil([(id)module valueForKey:@"pendingCropAsset"], @"the pick never reached the cropper");
  return module;
}

- (NSDictionary *)crop:(NSString *)path options:(NSDictionary *)options to:(UIImage *)cropped
{
  __block NSDictionary *result = nil;
  XCTestExpectation *done = [self expectationWithDescription:@"crop resolved"];
  id<MediaPickerProbe> module = [self pickForCropping:path options:options onResult:^(NSDictionary *r) {
    result = r;
    [done fulfill];
  }];
  [module cropViewController:[UIViewController new]
              didCropToImage:cropped
                    withRect:CGRectMake(0, 0, cropped.size.width, cropped.size.height)
                       angle:0];
  [self waitForExpectations:@[done] timeout:60];
  return result;
}

/// Outside the module's own temp files, where the library's originals would be.
- (NSString *)galleryPath:(NSString *)name
{
  NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"gallery"];
  [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  return [dir stringByAppendingPathComponent:name];
}

- (NSString *)write:(UIImage *)image as:(NSString *)type named:(NSString *)name
{
  NSString *path = [self galleryPath:name];
  CGImageDestinationRef out = CGImageDestinationCreateWithURL(
      (__bridge CFURLRef)[NSURL fileURLWithPath:path], (__bridge CFStringRef)type, 1, NULL);
  XCTAssertTrue(out != NULL, @"cannot write %@", type);
  CGImageDestinationAddImage(out, image.CGImage, NULL);
  XCTAssertTrue(CGImageDestinationFinalize(out));
  CFRelease(out);
  return path;
}

- (NSString *)pathOf:(NSDictionary *)asset
{
  return [asset[@"uri"] substringFromIndex:@"file://".length];
}

/// What is said about a file has to match what is in it.
- (void)assertDescribesItsBytes:(NSDictionary *)asset
{
  NSURL *url = [NSURL fileURLWithPath:[self pathOf:asset]];
  CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
  XCTAssertTrue(source != NULL);
  UTType *type = [UTType typeWithIdentifier:(__bridge NSString *)CGImageSourceGetType(source)];
  CFRelease(source);
  XCTAssertEqualObjects(asset[@"type"], type.preferredMIMEType);
  XCTAssertEqualObjects([UTType typeWithFilenameExtension:url.pathExtension], type, @"uri: %@", url);
  XCTAssertEqualObjects([UTType typeWithFilenameExtension:[asset[@"fileName"] pathExtension]], type,
                        @"fileName: %@", asset[@"fileName"]);
}

- (void)testAGifIsReportedAsAGif
{
  NSString *gif = [self write:[self imageOfSize:CGSizeMake(60, 40)] as:UTTypeGIF.identifier named:@"party.gif"];
  unsigned long long size = [[[NSFileManager defaultManager] attributesOfItemAtPath:gif error:nil] fileSize];

  NSDictionary *asset = [self onlyAssetOf:[self pick:@[gif] options:@{@"maxWidth": @20}]];

  XCTAssertEqualObjects(asset[@"type"], @"image/gif", @"re-encoding a GIF drops its animation");
  XCTAssertEqual([asset[@"fileSize"] unsignedLongLongValue], size);
  [self assertDescribesItsBytes:asset];
}

- (void)testAGifOverItsBudgetIsNotFlattened
{
  NSString *gif = [self write:[self imageOfSize:CGSizeMake(600, 400)] as:UTTypeGIF.identifier named:@"big.gif"];

  NSDictionary *asset = [self onlyAssetOf:[self pick:@[gif] options:@{@"maxImageFileSize": @100}]];

  XCTAssertEqualObjects(asset[@"type"], @"image/gif");
}

- (void)testAPngResizedWithForceJpgOffStaysAPng
{
  NSString *png = [self write:[self imageOfSize:CGSizeMake(400, 200)] as:UTTypePNG.identifier named:@"logo.png"];

  NSDictionary *asset = [self onlyAssetOf:[self pick:@[png] options:@{@"forceJpg": @NO, @"maxWidth": @100}]];

  XCTAssertEqualObjects(asset[@"type"], @"image/png");
  XCTAssertEqualObjects(asset[@"width"], @100);
  [self assertDescribesItsBytes:asset];
}

- (void)testAHeicIsReportedAsWhatItIs
{
  UIImage *image = [self imageOfSize:CGSizeMake(400, 200)];
  NSString *heic = [self write:image as:UTTypeHEIC.identifier named:@"IMG_0001.heic"];

  NSDictionary *kept = [self onlyAssetOf:[self pick:@[heic] options:@{@"forceJpg": @NO}]];
  XCTAssertEqualObjects(kept[@"type"], @"image/heic");
  [self assertDescribesItsBytes:kept];

  NSDictionary *converted = [self onlyAssetOf:[self pick:@[heic] options:@{}]];
  XCTAssertEqualObjects(converted[@"type"], @"image/jpeg");
  [self assertDescribesItsBytes:converted];
}

- (void)testTransparencyBecomesWhiteInAJpeg
{
  UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
  format.scale = 1.0;
  format.opaque = NO;
  UIImage *clear = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(100, 100) format:format]
      imageWithActions:^(UIGraphicsImageRendererContext *ctx) {}];
  NSString *png = [self write:clear as:UTTypePNG.identifier named:@"clear.png"];

  for (NSDictionary *options in @[@{}, @{@"maxWidth": @50}]) {
    NSDictionary *asset = [self onlyAssetOf:[self pick:@[png] options:options]];
    CGImageRef out = [UIImage imageWithContentsOfFile:[self pathOf:asset]].CGImage;
    uint8_t pixel[4] = {0};
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixel, 1, 1, 8, 4, rgb,
                                                 (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextDrawImage(context, CGRectMake(0, 0, 1, 1), out);
    CGContextRelease(context);
    CGColorSpaceRelease(rgb);
    XCTAssertTrue(pixel[0] > 250 && pixel[1] > 250 && pixel[2] > 250, @"%@ gave %d,%d,%d", options,
                  pixel[0], pixel[1], pixel[2]);
  }
}

/// An iPhone stores a portrait shot as landscape pixels plus a rotation, and the
/// size reported has to be the one it is seen at.
- (void)testAPortraitPhotoIsReportedUpright
{
  UIImage *stored = [self imageOfSize:CGSizeMake(1200, 900)];
  UIImage *portrait = [UIImage imageWithCGImage:stored.CGImage scale:1 orientation:UIImageOrientationRight];
  NSString *onDisk = [self galleryPath:@"portrait.jpg"];
  XCTAssertTrue([UIImageJPEGRepresentation(portrait, 1) writeToFile:onDisk atomically:YES]);

  NSDictionary *shot = [self onlyAssetOf:[self captureWithOptions:@{} info:@{
    UIImagePickerControllerMediaType: UTTypeImage.identifier,
    UIImagePickerControllerOriginalImage: portrait}]];
  XCTAssertEqualObjects(shot[@"width"], @900);
  XCTAssertEqualObjects(shot[@"height"], @1200);

  for (NSDictionary *options in @[@{}, @{@"quality": @0.5}, @{@"maxImageFileSize": @20000}]) {
    NSDictionary *asset = [self onlyAssetOf:[self pick:@[onDisk] options:options]];
    XCTAssertLessThan([asset[@"width"] doubleValue], [asset[@"height"] doubleValue], @"options: %@", options);
  }
}

- (void)testAFileThatIsNotAnImageIsAnError
{
  NSString *broken = [self galleryPath:@"broken.jpg"];
  XCTAssertTrue([@"not a jpeg" writeToFile:broken atomically:YES encoding:NSUTF8StringEncoding error:nil]);

  XCTAssertEqualObjects([self pick:@[broken] options:@{}][@"errorCode"], @"cannot_process_asset");
}

/// iOS can say a load finished and still hand over a file with nothing in it.
- (void)testAnEmptyFileIsAnError
{
  NSString *photo = [self galleryPath:@"empty.jpg"];
  NSString *clip = [self galleryPath:@"empty.mov"];
  for (NSString *path in @[photo, clip]) XCTAssertTrue([[NSData data] writeToFile:path atomically:YES]);

  XCTAssertEqualObjects([self pick:@[photo] options:@{}][@"errorCode"], @"cannot_process_asset");
  XCTAssertEqualObjects([self pick:@[photo] options:@{@"forceJpg": @NO}][@"errorCode"], @"cannot_process_asset");
  XCTAssertEqualObjects([self pick:@[clip] options:@{@"mediaType": @"video"}][@"errorCode"], @"cannot_process_asset");
}

- (void)testPicksComeBackInTheOrderTheyWerePicked
{
  NSMutableArray *paths = [NSMutableArray array];
  // The first is by far the slowest to process, so finishing order is not pick order.
  for (NSNumber *edge in @[@4000, @60, @900, @30]) {
    [paths addObject:[self write:[self imageOfSize:CGSizeMake(edge.doubleValue, edge.doubleValue)]
                              as:UTTypePNG.identifier
                           named:[NSString stringWithFormat:@"%@.png", edge]]];
  }

  NSArray *assets = [self pick:paths options:@{@"selectionLimit": @0}][@"assets"];

  XCTAssertEqualObjects([assets valueForKey:@"width"], (@[@4000, @60, @900, @30]));
}

#pragma mark - pick then crop

/// The budget is for what comes out of the cropper. Meeting it before would hand
/// the user an already degraded photo to crop.
- (void)testAPhotoReachesTheCropperUncompressed
{
  NSString *photo = [self write:[self imageOfSize:CGSizeMake(3000, 2000)] as:UTTypeJPEG.identifier named:@"photo.jpg"];

  id<MediaPickerProbe> module = [self pickForCropping:photo
                                              options:@{@"maxImageFileSize": @5000}
                                             onResult:^(NSDictionary *r) {}];

  XCTAssertEqualObjects([(id)module valueForKey:@"pendingCropAsset"][@"width"], @3000);
}

- (void)testACropThatMeetsTheBudgetIsNotReportedAsSkipped
{
  NSString *photo = [self write:[self imageOfSize:CGSizeMake(3000, 2000)] as:UTTypeJPEG.identifier named:@"photo.jpg"];

  NSDictionary *asset = [self onlyAssetOf:
      [self crop:photo
         options:@{@"maxImageFileSize": @50000, @"minimumFileSizeForCompress": @(10 * 1024 * 1024)}
              to:[self imageOfSize:CGSizeMake(100, 100)]]];

  XCTAssertLessThan([asset[@"fileSize"] intValue], 50000);
  XCTAssertNil(asset[@"compressionSkipped"], @"the crop is under its budget");
}

- (void)testCroppingWorksWithoutATempFile
{
  NSString *photo = [self write:[self imageOfSize:CGSizeMake(600, 400)] as:UTTypeJPEG.identifier named:@"photo.jpg"];

  NSDictionary *asset = [self onlyAssetOf:
      [self crop:photo
         options:@{@"writeTempFile": @NO, @"includeBase64": @YES}
              to:[self imageOfSize:CGSizeMake(100, 100)]]];

  XCTAssertEqualObjects(asset[@"uri"], [NSNull null]);
  NSData *data = [[NSData alloc] initWithBase64EncodedString:asset[@"base64"] options:0];
  XCTAssertEqual([UIImage imageWithData:data].size.width, 100, @"base64 is not the cropped photo");
}

/// The caller only ever learns of the cropped file, so nothing else may be left
/// for it to clean.
- (void)testAPickedPhotoLeavesOnlyItsCropBehind
{
  [self cleanTempFile:@""];
  NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"rn_media_picker"];
  NSString *photo = [self write:[self imageOfSize:CGSizeMake(600, 400)] as:UTTypeJPEG.identifier named:@"photo.jpg"];

  NSDictionary *asset = [self onlyAssetOf:[self crop:photo options:@{} to:[self imageOfSize:CGSizeMake(100, 100)]]];

  [self assertFileBackedAsset:asset];
  XCTAssertEqualObjects(asset[@"originalPath"], @"asset-photo.jpg");
  XCTAssertEqualObjects([[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil],
                        @[[self pathOf:asset].lastPathComponent]);
  [self cleanTempFile:asset[@"uri"]];

  __block NSDictionary *result = nil;
  id<MediaPickerProbe> module = [self pickForCropping:photo options:@{} onResult:^(NSDictionary *r) { result = r; }];
  [module cropViewController:[UIViewController new] didFinishCancelled:YES];
  XCTAssertEqualObjects(result[@"didCancel"], @YES);
  XCTAssertEqualObjects([[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil], @[]);
}

#pragma mark - compressMedia

- (NSDictionary *)compress:(NSString *)path options:(NSDictionary *)options
{
  __block NSDictionary *result = nil;
  XCTestExpectation *done = [self expectationWithDescription:@"compressMedia resolved"];
  NSMutableDictionary *all = [@{@"path": path} mutableCopy];
  [all addEntriesFromDictionary:options];
  id<MediaPickerProbe> module = [[NSClassFromString(@"MediaPicker") alloc] init];
  [module compressMedia:all resolve:^(id r) {
    result = r;
    [done fulfill];
  } reject:^(NSString *a, NSString *b, NSError *e) {}];
  [self waitForExpectations:@[done] timeout:60];
  return result;
}

/// The caller may still be showing the file, one of the module's own included.
- (void)testCompressMediaLeavesTheFileItWasGivenInPlace
{
  NSString *photo = [self write:[self imageOfSize:CGSizeMake(1200, 900)] as:UTTypeJPEG.identifier named:@"photo.jpg"];
  NSDictionary *picked = [self onlyAssetOf:[self pick:@[photo] options:@{}]];
  XCTAssertGreaterThan([picked[@"fileSize"] intValue], 5000, @"already under budget, so this proves nothing");

  NSDictionary *compressed = [self onlyAssetOf:[self compress:picked[@"uri"] options:@{@"maxImageFileSize": @5000}]];

  XCTAssertLessThanOrEqual([compressed[@"fileSize"] intValue], 5000);
  XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:[self pathOf:picked]], @"the picked file was deleted");
}

- (void)testAPathMayBePercentEncodedOrNot
{
  UIImage *image = [self imageOfSize:CGSizeMake(1200, 900)];
  NSString *spaced = [self write:image as:UTTypeJPEG.identifier named:@"my photo.jpg"];
  NSString *percent = [self write:image as:UTTypeJPEG.identifier named:@"100%20off.jpg"];

  for (NSString *path in @[[NSURL fileURLWithPath:spaced].absoluteString,
                           [@"file://" stringByAppendingString:spaced], spaced,
                           [NSURL fileURLWithPath:percent].absoluteString,
                           [@"file://" stringByAppendingString:percent], percent]) {
    NSDictionary *result = [self compress:path options:@{@"maxImageFileSize": @5000}];
    XCTAssertNil(result[@"errorCode"], @"%@: %@", path, result[@"errorMessage"]);
  }
}

#pragma mark - result shape

/// `deselected` only belongs to a pick that sent `preselected`; JS fills in an
/// empty one for every other call.
- (void)testDeselectedIsOnlyReportedWhenThereIsOne
{
  Class<MPKResultsProbe> results = NSClassFromString(@"MPKResults");

  XCTAssertNil([results successWithAssets:@[] deselected:nil][@"deselected"]);
  XCTAssertEqualObjects([results successWithAssets:@[] deselected:@[@"a"]][@"deselected"], @[@"a"]);
}

@end
