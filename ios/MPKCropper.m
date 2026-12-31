#import "MPKCropper.h"

#import "MPKImageProcessing.h"

@implementation MPKCropper

+ (TOCropViewController *)cropperForImage:(UIImage *)image options:(NSDictionary *)options
{
  BOOL circle = [options[@"cropperCircleOverlay"] boolValue];
  BOOL freeStyle = [options[@"freeStyleCropEnabled"] boolValue];
  CGFloat cropWidth = [options[@"cropWidth"] floatValue];
  CGFloat cropHeight = [options[@"cropHeight"] floatValue];

  TOCropViewCroppingStyle style =
      circle ? TOCropViewCroppingStyleCircular : TOCropViewCroppingStyleDefault;
  TOCropViewController *cropper = [[TOCropViewController alloc] initWithCroppingStyle:style
                                                                                image:image];
  cropper.title = options[@"cropperToolbarTitle"];
  cropper.doneButtonTitle = options[@"cropperChooseText"];
  cropper.cancelButtonTitle = options[@"cropperCancelText"];
  cropper.aspectRatioPickerButtonHidden = YES;
  // The cropper's own cross-dissolve moves the presenting view into the transition's container when it closes.
  // A sheet never gets its view back and is left blank. With this style the system's transition runs instead.
  cropper.modalTransitionStyle = UIModalTransitionStyleCoverVertical;

  if (cropWidth > 0 && cropHeight > 0) {
    cropper.customAspectRatio = CGSizeMake(cropWidth, cropHeight);
    cropper.aspectRatioLockEnabled = !freeStyle;
    cropper.resetAspectRatioEnabled = freeStyle;
  }
  return cropper;
}

+ (UIImage *)outputForCrop:(UIImage *)image options:(NSDictionary *)options
{
  CGFloat cropWidth = [options[@"cropWidth"] floatValue];
  CGFloat cropHeight = [options[@"cropHeight"] floatValue];
  if (cropWidth <= 0 || cropHeight <= 0) return image;

  return [options[@"freeStyleCropEnabled"] boolValue]
      ? [MPKImageProcessing image:image scaledToMaxWidth:cropWidth maxHeight:cropHeight]
      : [MPKImageProcessing image:image resizedExactlyToWidth:cropWidth height:cropHeight];
}

+ (CGRect)rect:(CGRect)rect onPhotoOfSize:(CGSize)size turnedBy:(NSInteger)angle
{
  CGAffineTransform turn = CGAffineTransformMakeRotation(angle * M_PI / 180.0);
  // Turning is around the corner, which leaves the photo beside it.
  CGRect turned = CGRectApplyAffineTransform((CGRect){CGPointZero, size}, turn);
  turn = CGAffineTransformConcat(turn, CGAffineTransformMakeTranslation(-turned.origin.x, -turned.origin.y));

  CGRect source = CGRectApplyAffineTransform(rect, CGAffineTransformInvert(turn));
  return CGRectMake(round(source.origin.x), round(source.origin.y), round(source.size.width),
                    round(source.size.height));
}

@end
