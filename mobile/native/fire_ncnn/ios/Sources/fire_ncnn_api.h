#pragma once

#ifdef __cplusplus
extern "C" {
#endif

#if defined(_WIN32)
#define FIRE_API __declspec(dllexport)
#else
#define FIRE_API __attribute__((visibility("default")))
#endif

/** Each detection: x1, y1, x2, y2, score, class_id (6 floats). */
#define FIRE_DET_STRIDE 6
#define FIRE_MAX_DETS 64
#define FIRE_NUM_CLASSES 2

/** Load ncnn param/bin. Returns 0 on success. */
FIRE_API int fire_ncnn_init(const char* param_path, const char* bin_path);

FIRE_API void fire_ncnn_release(void);

/**
 * Detect fire/smoke from RGBA8888 frame (letterbox 640) and run NMS.
 * out_dets: float[max_dets * 6] = x1,y1,x2,y2,score,class in source pixels.
 * Returns number of detections after NMS (>=0) or negative on error.
 */
FIRE_API int fire_ncnn_detect(const unsigned char* rgba, int width, int height,
                              float* out_dets, int max_dets, float conf_thresh);

/** Expected network input size (640). */
FIRE_API int fire_ncnn_input_size(void);

#ifdef __cplusplus
}
#endif
