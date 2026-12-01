#ifndef RUNNER_COM_GUARD_H_
#define RUNNER_COM_GUARD_H_

#include <objbase.h>

#include <functional>
#include <utility>

// Initializes a COM apartment and destroys later stack objects before CoUninitialize (#379, H-20).
class ScopedComApartment {
 public:
  explicit ScopedComApartment(DWORD coinit = COINIT_APARTMENTTHREADED)
      : ScopedComApartment([coinit]() { return ::CoInitializeEx(nullptr, coinit); },
                           []() { ::CoUninitialize(); }) {}

  template <typename InitFn, typename UninitFn>
  ScopedComApartment(InitFn init, UninitFn uninit)
      : hr_(init()), uninit_(std::move(uninit)) {}

  ~ScopedComApartment() {
    if (SUCCEEDED(hr_) && uninit_) uninit_();
  }

  ScopedComApartment(const ScopedComApartment&) = delete;
  ScopedComApartment& operator=(const ScopedComApartment&) = delete;

  bool ok() const noexcept { return SUCCEEDED(hr_); }
  HRESULT hr() const noexcept { return hr_; }

 private:
  HRESULT hr_ = E_FAIL;
  std::function<void()> uninit_;
};

// Completes a WinRT deferral on scope exit unless ownership is transferred via Release() (#379, H-20).
template <typename Deferral>
class ScopedDeferral {
 public:
  explicit ScopedDeferral(Deferral deferral) : deferral_(std::move(deferral)) {}

  ~ScopedDeferral() {
    if (!active_) return;
    try {
      deferral_.Complete();
    } catch (...) {
    }
  }

  ScopedDeferral(const ScopedDeferral&) = delete;
  ScopedDeferral& operator=(const ScopedDeferral&) = delete;

  void CompleteNow() {
    if (!active_) return;
    active_ = false;
    try {
      deferral_.Complete();
    } catch (...) {
    }
  }

  Deferral Release() {
    active_ = false;
    return std::move(deferral_);
  }

 private:
  Deferral deferral_;
  bool active_ = true;
};

#endif  // RUNNER_COM_GUARD_H_
