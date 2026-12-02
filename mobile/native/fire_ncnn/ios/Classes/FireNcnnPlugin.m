#import "FireNcnnPlugin.h"
#import <stdint.h>
#import <stdlib.h>

void FireNcnnTouch(void) {
  volatile intptr_t keep = 0;
  keep ^= (intptr_t)(void*)&fire_ncnn_init;
  keep ^= (intptr_t)(void*)&fire_ncnn_release;
  keep ^= (intptr_t)(void*)&fire_ncnn_detect;
  keep ^= (intptr_t)(void*)&fire_ncnn_input_size;
  if (keep == 0x7fffffff) {
    abort();
  }
}

@implementation FireNcnnPlugin
+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar>*)registrar {
  FireNcnnTouch();
}
@end
