// 在华为系设备上把「华为登录」按钮排到所有第三方登录按钮的最前面。
//
// 实现分两步：
//   1. 这里根据 User-Agent 判断是否为华为系设备，是则给 <html> 加上 huawei-device 类；
//   2. 样式表 huawei-login.scss 用 flex order 把 .btn-social.huawei 置顶。
//
// 用 CSS 的 order 而不是移动 DOM，登录按钮无论何时渲染都不会错过这次调整。
const HUAWEI_DEVICE_UA = /HUAWEI|HONOR|HarmonyOS|OpenHarmony|ArkWeb|HMSCore/i;

function settingEnabled(container) {
  try {
    const siteSettings =
      container.lookup("service:site-settings") ||
      container.lookup("site-settings:main");
    if (siteSettings) {
      return !!siteSettings.huawei_login_first_on_huawei_device;
    }
  } catch (e) {
    // 忽略，继续尝试下面的兜底方式
  }

  try {
    return (
      typeof settings !== "undefined" &&
      !!settings.huawei_login_first_on_huawei_device
    );
  } catch (e) {
    return false;
  }
}

export default {
  name: "huawei-login-first-on-huawei-device",

  initialize(container) {
    if (!settingEnabled(container)) {
      return;
    }

    if (!HUAWEI_DEVICE_UA.test(navigator.userAgent || "")) {
      return;
    }

    document.documentElement.classList.add("huawei-device");
  },
};
