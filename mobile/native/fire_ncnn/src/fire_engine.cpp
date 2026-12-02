#include "fire_ncnn_api.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <mutex>
#include <vector>

#if __has_include(<ncnn/net.h>)
#include <ncnn/net.h>
#elif __has_include("net.h")
#include "net.h"
#else
#include <ncnn/net.h>
#endif

namespace {

std::mutex g_mu;
ncnn::Net* g_net = nullptr;
constexpr int kInput = 320;
constexpr int kNumClasses = FIRE_NUM_CLASSES;
constexpr float kNmsIou = 0.45f;

// Ultralytics YOLOv8: pixel / 255
const float kMean[3] = {0.f, 0.f, 0.f};
const float kNorm[3] = {1.f / 255.f, 1.f / 255.f, 1.f / 255.f};

struct Det {
  float x1, y1, x2, y2, score;
  int cls;
};

float clampf(float v, float lo, float hi) {
  return std::max(lo, std::min(hi, v));
}

float iou(const Det& a, const Det& b) {
  const float xx1 = std::max(a.x1, b.x1);
  const float yy1 = std::max(a.y1, b.y1);
  const float xx2 = std::min(a.x2, b.x2);
  const float yy2 = std::min(a.y2, b.y2);
  const float w = std::max(0.f, xx2 - xx1);
  const float h = std::max(0.f, yy2 - yy1);
  const float inter = w * h;
  const float uni =
      (a.x2 - a.x1) * (a.y2 - a.y1) + (b.x2 - b.x1) * (b.y2 - b.y1) - inter;
  return uni > 0.f ? inter / uni : 0.f;
}

void nms_inplace(std::vector<Det>& dets, float iou_thr) {
  std::sort(dets.begin(), dets.end(),
            [](const Det& a, const Det& b) { return a.score > b.score; });
  std::vector<char> removed(dets.size(), 0);
  std::vector<Det> kept;
  kept.reserve(dets.size());
  for (size_t i = 0; i < dets.size(); ++i) {
    if (removed[i]) continue;
    kept.push_back(dets[i]);
    for (size_t j = i + 1; j < dets.size(); ++j) {
      if (removed[j]) continue;
      if (dets[i].cls != dets[j].cls) continue;
      if (iou(dets[i], dets[j]) > iou_thr) removed[j] = 1;
    }
  }
  dets.swap(kept);
}

/** Ultralytics YOLOv8 output0: [1, 6, 2100] (0=fire, 1=smoke). */
void parse_output(const ncnn::Mat& out, float conf, float pad_x, float pad_y,
                  float scale, int orig_w, int orig_h, std::vector<Det>& dets) {
  int channels = 0;
  int anchors = 0;
  const float* base = nullptr;
  int stride_ch = 0;

  if (out.dims == 3 && out.c >= (4 + kNumClasses)) {
    channels = out.c;
    anchors = out.w * out.h;
    base = out.channel(0);
    stride_ch = anchors;
  } else if (out.dims == 2 || (out.h >= (4 + kNumClasses) && out.w > 1)) {
    channels = out.h;
    anchors = out.w;
    base = (const float*)out.data;
    stride_ch = anchors;
  } else if (out.w >= (4 + kNumClasses) && out.h > 1) {
    channels = out.w;
    anchors = out.h;
    for (int i = 0; i < anchors; ++i) {
      const float* row = out.row(i);
      float best = 0.f;
      int best_c = -1;
      for (int c = 0; c < kNumClasses; ++c) {
        const float s = row[4 + c];
        if (s > best) {
          best = s;
          best_c = c;
        }
      }
      if (best < conf || best_c < 0) continue;
      const float cx = row[0];
      const float cy = row[1];
      const float bw = row[2];
      const float bh = row[3];
      Det d;
      d.x1 = clampf((cx - bw * 0.5f - pad_x) / scale, 0.f, float(orig_w - 1));
      d.y1 = clampf((cy - bh * 0.5f - pad_y) / scale, 0.f, float(orig_h - 1));
      d.x2 = clampf((cx + bw * 0.5f - pad_x) / scale, 0.f, float(orig_w - 1));
      d.y2 = clampf((cy + bh * 0.5f - pad_y) / scale, 0.f, float(orig_h - 1));
      d.score = best;
      d.cls = best_c;
      if (d.x2 > d.x1 && d.y2 > d.y1) dets.push_back(d);
    }
    return;
  } else {
    return;
  }

  if (channels < 4 + kNumClasses || anchors <= 0) return;

  auto ch_ptr = [&](int c) -> const float* {
    if (out.dims == 3 && out.c >= (4 + kNumClasses)) {
      return out.channel(c);
    }
    return base + c * stride_ch;
  };

  const float* cx_p = ch_ptr(0);
  const float* cy_p = ch_ptr(1);
  const float* w_p = ch_ptr(2);
  const float* h_p = ch_ptr(3);

  for (int i = 0; i < anchors; ++i) {
    float best = 0.f;
    int best_c = -1;
    for (int c = 0; c < kNumClasses; ++c) {
      const float s = ch_ptr(4 + c)[i];
      if (s > best) {
        best = s;
        best_c = c;
      }
    }
    if (best < conf || best_c < 0) continue;
    const float cx = cx_p[i];
    const float cy = cy_p[i];
    const float bw = w_p[i];
    const float bh = h_p[i];
    Det d;
    d.x1 = clampf((cx - bw * 0.5f - pad_x) / scale, 0.f, float(orig_w - 1));
    d.y1 = clampf((cy - bh * 0.5f - pad_y) / scale, 0.f, float(orig_h - 1));
    d.x2 = clampf((cx + bw * 0.5f - pad_x) / scale, 0.f, float(orig_w - 1));
    d.y2 = clampf((cy + bh * 0.5f - pad_y) / scale, 0.f, float(orig_h - 1));
    d.score = best;
    d.cls = best_c;
    if (d.x2 > d.x1 && d.y2 > d.y1) dets.push_back(d);
  }
}

}  // namespace

extern "C" int fire_ncnn_init(const char* param_path, const char* bin_path) {
  std::lock_guard<std::mutex> lock(g_mu);
  if (g_net) {
    delete g_net;
    g_net = nullptr;
  }
  if (!param_path || !bin_path) return -1;
  g_net = new ncnn::Net();
  g_net->opt.use_vulkan_compute = false;
  g_net->opt.num_threads = 2;
  if (g_net->load_param(param_path) != 0) {
    delete g_net;
    g_net = nullptr;
    return -2;
  }
  if (g_net->load_model(bin_path) != 0) {
    delete g_net;
    g_net = nullptr;
    return -3;
  }
  return 0;
}

extern "C" void fire_ncnn_release(void) {
  std::lock_guard<std::mutex> lock(g_mu);
  if (g_net) {
    delete g_net;
    g_net = nullptr;
  }
}

extern "C" int fire_ncnn_input_size(void) { return kInput; }

extern "C" int fire_ncnn_detect(const unsigned char* rgba, int width, int height,
                                float* out_dets, int max_dets,
                                float conf_thresh) {
  std::lock_guard<std::mutex> lock(g_mu);
  if (!g_net || !rgba || width <= 0 || height <= 0 || !out_dets || max_dets <= 0)
    return -1;
  if (conf_thresh <= 0.f) conf_thresh = 0.35f;

  // Letterbox keep aspect -> 320x320
  const float scale =
      std::min(float(kInput) / float(width), float(kInput) / float(height));
  const int new_w = std::max(1, int(std::round(width * scale)));
  const int new_h = std::max(1, int(std::round(height * scale)));
  const float pad_x = (kInput - new_w) * 0.5f;
  const float pad_y = (kInput - new_h) * 0.5f;

  ncnn::Mat in = ncnn::Mat::from_pixels_resize(
      rgba, ncnn::Mat::PIXEL_RGBA2RGB, width, height, new_w, new_h);
  ncnn::Mat in_pad;
  ncnn::copy_make_border(in, in_pad, int(pad_y), kInput - new_h - int(pad_y),
                         int(pad_x), kInput - new_w - int(pad_x),
                         ncnn::BORDER_CONSTANT, 114.f);
  in_pad.substract_mean_normalize(kMean, kNorm);

  ncnn::Extractor ex = g_net->create_extractor();
  if (ex.input("images", in_pad) != 0) {
    const std::vector<int>& in_indexes = g_net->input_indexes();
    if (in_indexes.empty() || ex.input(in_indexes[0], in_pad) != 0) return -4;
  }

  ncnn::Mat out;
  if (ex.extract("output0", out) != 0) {
    const std::vector<int>& out_indexes = g_net->output_indexes();
    if (out_indexes.empty() || ex.extract(out_indexes[0], out) != 0) return -5;
  }

  std::vector<Det> dets;
  dets.reserve(64);
  parse_output(out, conf_thresh, pad_x, pad_y, scale, width, height, dets);
  nms_inplace(dets, kNmsIou);

  const int n = std::min(max_dets, static_cast<int>(dets.size()));
  for (int i = 0; i < n; ++i) {
    float* o = out_dets + i * FIRE_DET_STRIDE;
    o[0] = dets[i].x1;
    o[1] = dets[i].y1;
    o[2] = dets[i].x2;
    o[3] = dets[i].y2;
    o[4] = dets[i].score;
    o[5] = float(dets[i].cls);
  }
  return n;
}
