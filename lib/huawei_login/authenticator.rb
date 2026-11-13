# frozen_string_literal: true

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
      SiteSetting.huawei_login_enabled? &&
        SiteSetting.huawei_login_client_id.present? &&
        SiteSetting.huawei_login_client_secret.present?
    end

    def register_middleware(omniauth)
      omniauth.provider :huawei,
                        setup: lambda { |env|
                          strategy = env["omniauth.strategy"]
                          strategy.options[:client_id] = SiteSetting.huawei_login_client_id
                          strategy.options[:client_secret] =
                            SiteSetting.huawei_login_client_secret
                        }
    end

    # 只有在授权时申请了 email scope 才会返回邮箱，且华为侧不保证已验证，
    # 因此不把它当作已验证邮箱去自动关联已有账号。
    def primary_email_verified?(auth_token)
      false
    end
  end
end
