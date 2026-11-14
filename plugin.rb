# frozen_string_literal: true

# name: discourse-huawei-login
# about: 允许用户使用华为账号（HUAWEI ID）OAuth 2.0 登录到您的 Discourse 论坛。
# version: 0.4.0
# authors: 徐晓伟<xuxiaowei@xuxiaowei.com.cn>
# url: https://cnb.cool/xuxiaowei.com.cn/discourse-huawei-login

require_relative "lib/huawei_login/authenticator"
require_relative "lib/huawei_login/credentials"
require_relative "lib/huawei_login/id_token"
require_relative "lib/huawei_login/user_api_key_issuer"
require_relative "lib/omniauth/strategies/huawei"

register_svg_icon "huawei" if respond_to?(:register_svg_icon)

register_asset "stylesheets/huawei-login.scss"

enabled_site_setting :huawei_login_enabled

auth_provider title_setting: "huawei_login_button_title",
              icon: "huawei",
              authenticator: HuaweiLogin::Authenticator.new

after_initialize do
  # 插件 app/controllers 下的控制器不会被自动加载，必须显式 require；
  # 否则路由能匹配，但会报 uninitialized constant HuaweiLogin::NativeController（404）。
  # 路径相对于本 plugin.rb（仓库根目录），不是 ../app。
  require_relative "app/controllers/huawei_login/native_controller"

  Discourse::Application.routes.append do
    get "/huawei-login/status" => "huawei_login/native#status"
    post "/huawei-login/challenge" => "huawei_login/native#challenge"
    post "/huawei-login/user-api-key" => "huawei_login/native#create"
  end
end
