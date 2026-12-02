#import <Flutter/Flutter.h>

#ifdef __cplusplus
extern "C" {
#endif
void FireNcnnTouch(void);
int fire_ncnn_init(const char*, const char*);
void fire_ncnn_release(void);
int fire_ncnn_detect(const unsigned char*, int, int, float*, int, float);
int fire_ncnn_input_size(void);
#ifdef __cplusplus
}
#endif

@interface FireNcnnPlugin : NSObject <FlutterPlugin>
@end
