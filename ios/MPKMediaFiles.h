#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The module's temp directory, and what it needs to know about files in general.
@interface MPKMediaFiles : NSObject

+ (NSString *)tempDirectory;
+ (NSString *)tempPathWithExtension:(NSString *)extension;

/// A plain path for either a `file://` URI or a path that already is one. This
/// module's own URIs are plain paths, while other libraries percent-encode theirs,
/// so a URI is only decoded when nothing is at its literal spelling.
+ (NSString *)pathFromURI:(NSString *)uri;

/// Leaves any file outside the module's own temp directory alone.
+ (void)removeIfTemporary:(NSString *)path;

/// An empty path clears the whole temp directory.
+ (void)cleanTempFiles:(NSString *)path;

+ (NSString *)mimeTypeForPath:(NSString *)path;
+ (unsigned long long)fileSizeAtPath:(NSString *)path;

@end

NS_ASSUME_NONNULL_END
