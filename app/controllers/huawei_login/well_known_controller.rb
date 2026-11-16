# frozen_string_literal: true

module HuaweiLogin
  # HarmonyOS App Linking 的域名校验文件（按名称分组）。
  #
  #   GET /.well-known/huawei/<名称>/applinking.json
  #   → {"applinking":{"apps":[{"appIdentifier":"..."}]}}
  #
  # 名称与 appIdentifier 的对应关系见站点设置 huawei_login_applinking
  #（解析规则在 lib/huawei_login/app_linking.rb）。
  #
  # 这里**不**检查 huawei_login_enabled：AGC 在应用上架前就会来抓文件，登录开关关着也要能取到；
  # 也不检查登录状态：AGC 是匿名请求，不能要求登录。
  class WellKnownController < ::ApplicationController
    skip_before_action :check_xhr, raise: false
    skip_before_action :preload_json, raise: false
    skip_before_action :redirect_to_login_if_required, raise: false
    skip_before_action :verify_authenticity_token, raise: false

    def applinking
      app_ids = HuaweiLogin::AppLinking.lookup(SiteSetting.huawei_login_applinking, params[:name])

      if app_ids.empty?
        # 不缓存 404：名称配错还是还没配，改完设置立刻能取到。
        response.headers["Cache-Control"] = "no-store"
        return render json: { error: "applinking_not_found" }, status: 404
      end

      # 允许 nginx / CDN 缓存，AGC 重复抓取时不打 Rails；改设置最多 5 分钟生效。
      response.headers["Cache-Control"] = "public, max-age=300"
      render json: HuaweiLogin::AppLinking.payload(app_ids)
    end
  end
end
