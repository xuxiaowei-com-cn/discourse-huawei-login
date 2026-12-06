# frozen_string_literal: true

require_relative "credentials"

module HuaweiLogin
  class Authenticator < ::Auth::ManagedAuthenticator
    def name
      "huawei"
    end

    def display_name
      I18n.t("huawei_login.name", default: "华为")
    end

    def provider_url
      "https://www.huawei.com"
    end

    def enabled?
      SiteSetting.huawei_login_enabled? && HuaweiLogin::Credentials.any?
    end

    def register_middleware(omniauth)
      omniauth.provider :huawei,
                        setup: lambda { |env|
                          strategy = env["omniauth.strategy"]
                          credentials = HuaweiLogin::Credentials.current
                          if credentials.nil?
                            # enabled? 已经保证不会走到这里；留空串让请求明确失败，而不是拿旧值登录
                            strategy.options[:client_id] = ""
                            strategy.options[:client_secret] = ""
                          else
                            strategy.options[:client_id] = credentials.client_id
                            strategy.options[:client_secret] = credentials.client_secret
                            # 只用于日志 / 排查：说明这次浏览器登录用的是鸿蒙还是安卓的凭证。
                            # 身份不靠它区分，UnionID 才是唯一身份。
                            env["huawei_login.platform"] = credentials.platform
                          end
                        }
    end

    # 只有在授权时申请了 email scope 才会返回邮箱，且华为侧不保证已验证，
    # 因此不把它当作已验证邮箱去自动关联已有账号。
    def primary_email_verified?(auth_token)
      false
    end

    # 允许已登录用户把华为账号绑定到自己的论坛账号：
    # Discourse 的「我的 → 偏好设置 → 关联账号」会走这条流程（/auth/huawei 时已有 current_user），
    # ManagedAuthenticator 会把 provider_uid=UnionID 关联到该用户。原生一键登录就按这条绑定关系找用户。
    def can_connect_existing_user?
      true
    end
  end
end
