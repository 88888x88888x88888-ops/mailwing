#ifndef RUNNER_SPLASH_WINDOW_H_
#define RUNNER_SPLASH_WINDOW_H_

#include <windows.h>

#include <atomic>
#include <chrono>
#include <thread>

class SplashWindow {
 public:
  SplashWindow() = default;
  ~SplashWindow();

  SplashWindow(const SplashWindow&) = delete;
  SplashWindow& operator=(const SplashWindow&) = delete;

  void Show(HINSTANCE instance);
  void Close();

  static void LogStartupEvent(const char* event,
                              const char* detail = nullptr);

 private:
  std::atomic<HWND> hwnd_{nullptr};
  std::atomic<bool> close_requested_{false};
  std::atomic<bool> has_shown_at_{false};
  std::chrono::steady_clock::time_point shown_at_{};
  std::thread worker_;
};

#endif  // RUNNER_SPLASH_WINDOW_H_
