#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
#ifdef __cplusplus
extern "C" {
#endif
void SFRunPython(NSString *source, NSString *session, BOOL reset,
                 void (^completion)(NSString *json));
#ifdef __cplusplus
}
#endif
NS_ASSUME_NONNULL_END
