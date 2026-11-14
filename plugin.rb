# frozen_string_literal: true

# name: discourse-huawei-login
# about: 允许用户使用华为账号（HUAWEI ID）OAuth 2.0 登录到您的 Discourse 论坛。
# version: 0.3.0
# authors: 徐晓伟<xuxiaowei@xuxiaowei.com.cn>
# url: https://cnb.cool/xuxiaowei.com.cn/discourse-huawei-login

require_relative "lib/huawei_login/authenticator"
require_relative "lib/omniauth/strategies/huawei"

register_svg_icon "huawei" if respond_to?(:register_svg_icon)

register_asset "stylesheets/huawei-login.scss"

enabled_site_setting :huawei_login_enabled

auth_provider title_setting: "huawei_login_button_title",
              icon: "huawei",
              authenticator: HuaweiLogin::Authenticator.new
