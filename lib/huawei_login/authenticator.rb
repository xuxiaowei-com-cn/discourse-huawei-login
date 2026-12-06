# frozen_string_literal: true

require_relative "credentials"
require_relative "phone"
require_relative "phone_registration"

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

    # 手机号自动注册：网页 OAuth 下，新账号原本要等用户在注册页填邮箱才会创建。
    # 开启「获取手机号」后，未注册用户直接在这里建号并把 result.user 设好，
    # 回调控制器就会走登录分支，用户不需要再填表单。
    def after_authenticate(auth_token, existing_account: nil)
      result = super
      auto_register_with_phone(auth_token, result)
      result
    end

    # 允许已登录用户把华为账号绑定到自己的论坛账号：
    # Discourse 的「我的 → 偏好设置 → 关联账号」会走这条流程（/auth/huawei 时已有 current_user），
    # ManagedAuthenticator 会把 provider_uid=UnionID 关联到该用户。原生一键登录就按这条绑定关系找用户。
    def can_connect_existing_user?
      true
    end

    private

    def auto_register_with_phone(auth_token, result)
      return if result.nil? || result.user.present?
      return unless HuaweiLogin::PhoneRegistration.enabled?

      phone = HuaweiLogin::Phone.from_auth_token(auth_token)
      return if phone.blank?

      user =
        HuaweiLogin::PhoneRegistration.register!(
          phone: phone,
          union_id: auth_token[:uid],
          profile: profile_from(auth_token),
        )
      return if user.nil?

      # super 已经按 UnionID 建好关联记录（user 为空），这里补上 user、头像与资料。
      after_create_account(user, result)

      result.user = user
      result.email = user.email
      # 手机号已由华为验证；邮箱是华为返回的邮箱或手机号占位邮箱。
      result.email_valid = true
      result.username = user.username
      result.name ||= user.name
    rescue StandardError => e
      # 自动注册失败不能阻断登录：回退到 Discourse 标准注册页。
      Rails.logger.error("[huawei-login] 手机号自动注册失败：#{e.class}: #{e.message}")
    end

    def profile_from(auth_token)
      info = auth_token[:info] || {}
      extra = auth_token[:extra] || {}
      raw = extra["raw_info"] || extra[:raw_info] || {}

      {
        name: raw["displayName"].presence || info[:name].presence || info["name"].presence,
        nickname: info[:nickname].presence || info["nickname"].presence,
        email: info[:email].presence || info["email"].presence || raw["email"].presence,
      }
    end
  end
end
