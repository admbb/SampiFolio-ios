#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface SFPythonCancellation : NSObject
@property (atomic, getter=isCancelled) BOOL cancelled;
@end

#ifdef __cplusplus
extern "C" {
#endif
void SFRunPython(NSString *source, NSString *session, BOOL reset,
                 void (^completion)(NSString *json));
void SFRunPythonCancellable(NSString *source, NSString *session, BOOL reset,
                            SFPythonCancellation * _Nullable cancellation,
                            void (^completion)(NSString *json));
#ifdef __cplusplus
}
#endif
NS_ASSUME_NONNULL_END
