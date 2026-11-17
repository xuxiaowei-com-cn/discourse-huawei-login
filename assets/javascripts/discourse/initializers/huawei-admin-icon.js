import { withPluginApi } from "discourse/lib/plugin-api";

export default {
  name: "huawei-admin-icon",

  initialize() {
    withPluginApi((api) => {
      // 后台侧边栏中插件入口默认使用齿轮图标，这里改为插件注册的华为 SVG 图标
      api.setAdminPluginIcon("discourse-huawei-login", "huawei");
    });
  },
};
