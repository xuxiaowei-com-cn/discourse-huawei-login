# frozen_string_literal: true

module HuaweiLogin
  # HarmonyOS App Linking 的域名校验文件（固定路径，AGC 只会抓这个地址）。
  #
  #   GET /.well-known/applinking.json
  #   → {"applinking":{"apps":[{"appIdentifier":"..."}]}}
  #
  # 应用列表来自站点设置 huawei_login_applinking
  #（解析规则在 lib/huawei_login/app_linking.rb）。
  #
  # 这里**不**检查 huawei_login_enabled：AGC 在应用上架前就会来抓文件，登录开关关着也要能取到；
  # 也不检查登录状态：AGC 是匿名请求，不能要求登录。
  # rubocop:disable Discourse/Plugins/CallRequiresPlugin -- AGC 抓取不依赖插件开关
  class WellKnownController < ::ApplicationController
    skip_before_action :check_xhr, raise: false
    skip_before_action :preload_json, raise: false
    skip_before_action :redirect_to_login_if_required, raise: false
    skip_before_action :verify_authenticity_token, raise: false

    def applinking
      app_ids = HuaweiLogin::AppLinking.app_ids(SiteSetting.huawei_login_applinking)

      if app_ids.empty?
        # 不缓存 404：配好之后立刻能取到。
        response.headers["Cache-Control"] = "no-store"
        return render json: { error: "applinking_not_configured" }, status: :not_found
      end

      # 允许 nginx / CDN 缓存，AGC 重复抓取时不打 Rails；改设置最多 5 分钟生效。
      response.headers["Cache-Control"] = "public, max-age=300"
      render json: HuaweiLogin::AppLinking.payload(app_ids)
    end
  end
end

# rubocop:enable Discourse/Plugins/CallRequiresPlugin
