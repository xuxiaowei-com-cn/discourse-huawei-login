# frozen_string_literal: true

require "digest"
require "securerandom"

module HuaweiLogin
  # 原生 App（鸿蒙 Account Kit / 华为安卓 HMS Account Kit）使用的登录与注册接口。
  #
  # 登录：App 不打开浏览器，直接用系统华为账号拿到 ID Token；插件本地验签后，
  # 按 sub（UnionID）找**已经绑定华为**的论坛用户，再签发用户 API Key。
  #
  # 注册：未绑定时返回一次性 registration_ticket；App 收集用户名 / 手机号 / 短信验证码
  # （discourse-sms 的注册 token）后调 /huawei-login/register，由插件建号、绑手机号、
  # 绑华为，再签发 api_key。只对同时安装并开启 discourse-sms 注册验证的论坛开放。
  #
  # 邮箱策略：华为侧不保证邮箱已验证；本部署把 ID Token 返回的邮箱视为已验证邮箱建号。
  # README 的风险说明必须与代码一起维护。
  class NativeController < ::ApplicationController
    requires_plugin "discourse-huawei-login"

    PLUGIN_NAME = "discourse-huawei-login"
    VERSION = "0.9.2"
    REGISTRATION_TICKET_TTL = 10.minutes
    MIN_USERNAME_LENGTH = 3
    SUGGESTED_USERNAME_LENGTH = 20

    skip_before_action :verify_authenticity_token, raise: false
    skip_before_action :check_xhr, raise: false
    skip_before_action :preload_json, raise: false
    # 这些接口本来就是给未登录的原生 App 调用的：login_required 站点也必须能取
    # status / challenge，否则 App 无法完成登录。真正的身份校验在 create 里按 sub
    # 查已绑定用户并检查账号状态。
    skip_before_action :redirect_to_login_if_required, raise: false
    skip_before_action :block_if_requires_login, raise: false
    skip_before_action :redirect_to_profile_if_required, raise: false

    before_action :ensure_native_enabled, only: %i[challenge create]
    before_action :ensure_registration_enabled, only: :register

    def status
      render json: {
        plugin: PLUGIN_NAME,
        version: VERSION,
        enabled: SiteSetting.huawei_login_enabled?,
        native: native_enabled?,
        bound_only: !registration_enabled?,
        # 是否允许未绑定用户在 App 内完成注册（需要 discourse-sms 的注册 token）。
        registration: registration_enabled?,
      }
    end

    def challenge
      return render_error("huawei_login.rate_limited", 429) if challenge_rate_limited?

      nonce = SecureRandom.hex(32)
      Discourse.cache.write(nonce_cache_key(nonce), true, expires_in: 5.minutes)
      render json: { nonce: nonce, expires_in: 300 }
    end

    def create
      return render_error("huawei_login.rate_limited", 429) if create_rate_limited?

      nonce = params[:nonce].to_s
      unless valid_nonce?(nonce) && Discourse.cache.read(nonce_cache_key(nonce))
        return render_error("huawei_login.nonce_mismatch", 422)
      end
      # 一次性消费：验签失败也不允许同一个 nonce 再试。
      Discourse.cache.delete(nonce_cache_key(nonce))

      token = params[:id_token].to_s
      return render_error("huawei_login.invalid_token", 401) if token.empty?

      replay_key = token_replay_cache_key(token)
      return render_error("huawei_login.token_replayed", 409) if Discourse.cache.read(replay_key)

      payload =
        HuaweiLogin::IdToken.verify(
          token,
          client_ids: allowed_client_ids,
          nonce: nonce,
          allow_missing_nonce: true,
        )
      # Token 验签通过后按哈希做一次性缓存；即使后面 not_linked / 限流，也不允许同一
      # 个 Token 再试。
      Discourse.cache.write(replay_key, true, expires_in: 10.minutes)

      subject = payload["sub"].to_s
      return render_error("huawei_login.rate_limited", 429) if subject_rate_limited?(subject)

      association =
        UserAssociatedAccount.find_by(provider_name: "huawei", provider_uid: subject)
      if association.nil? || association.user.nil?
        return render_not_linked(payload)
      end

      user = association.user
      return render_error("huawei_login.suspended", 403) if user.respond_to?(:suspended?) && user.suspended?

      # 先区分「邮箱还没验证」和「邮箱已验证但待审核」：前者是用户填写的邮箱
      # 还没点 Discourse 确认邮件，后者是账号已激活但 approved=false。
      if !user.active? && unconfirmed_email?(user)
        return render_error("huawei_login.email_unverified", 403)
      end

      # 默认遵守 must_approve_users；allow_pending_users 打开后，允许 active 但未审核的用户
      # 通过 App 内华为登录（仅用于调试 / 特殊站点，生产不建议绕过审核）。
      approval_ok =
        SiteSetting.huawei_login_allow_pending_users ||
          !user.respond_to?(:approved?) ||
          user.approved?
      unless user.active? && approval_ok
        return render_error("huawei_login.pending_approval", 403)
      end

      # Discourse 的 2FA 判断在 SecondFactorManager：User 没有 second_factor_enabled?，
      # 旧写法会被 respond_to? 跳过，等于不校验 2FA。
      second_factor_enabled =
        if user.respond_to?(:has_any_second_factor_methods_enabled?)
          user.has_any_second_factor_methods_enabled?
        elsif user.respond_to?(:second_factor_enabled?)
          user.second_factor_enabled?
        else
          false
        end
      if second_factor_enabled
        return render_error("huawei_login.second_factor_required", 403)
      end

      encrypted = HuaweiLogin::UserApiKeyIssuer.new(user: user, params: params).issue
      render json: { payload: encrypted }
    rescue HuaweiLogin::IdToken::Error => e
      Rails.logger.warn("[huawei-login] identity token rejected: #{e.reason} #{e.message}")
      if e.reason == :nonce
        render_error("huawei_login.nonce_mismatch", 422)
      else
        render_error("huawei_login.invalid_token", 401)
      end
    rescue HuaweiLogin::UserApiKeyIssuer::Error => e
      Rails.logger.warn("[huawei-login] API key issue failed: #{e.reason}")
      render_error("huawei_login.#{e.reason}", 422)
    rescue StandardError => e
      Rails.logger.error("[huawei-login] native login failed: #{e.class}: #{e.message}")
      render_error("huawei_login.internal", 500)
    end

    # 未绑定华为的用户在 App 内完成注册。
    #
    # 前置：create 返回的 registration_ticket（已验签的 sub / 华为邮箱）+
    # discourse-sms 的 registration_token（手机号已验证）+ 用户名 + 条款勾选。
    # 成功时建号、绑手机号、绑华为，并签发 api_key；论坛开了 must_approve_users 时
    # 只建号并返回 pending_approval，不签发 key。
    def register
      return render_error("huawei_login.rate_limited", 429) if registration_rate_limited?
      return render_error("huawei_login.registration_disabled", 404) unless registration_enabled?

      ticket = params[:registration_ticket].to_s
      data = ticket.present? ? Discourse.cache.read(registration_ticket_key(ticket)) : nil
      return render_error("huawei_login.registration_expired", 422) if data.nil?

      subject = data["sub"].to_s
      ticket_email = data["email"].to_s.strip.downcase
      ticket_email_verified = data["email_verified"] == true
      email = ticket_email.presence || params[:email].to_s.strip.downcase
      return render_error("huawei_login.email_required", 422) if email.empty?
      unless EmailAddressValidator.valid_value?(email) && EmailValidator.allowed?(email)
        return render_error("huawei_login.email_invalid", 422)
      end
      # 邮箱已被论坛账号占用：不能建新号，也不能自动关联；让用户网页登录后绑定。
      return render_error("huawei_login.email_taken", 422) if User.find_by_email(email).present?

      email_verified = ticket_email_verified && ticket_email.present?

      association =
        UserAssociatedAccount.find_by(provider_name: "huawei", provider_uid: subject)
      return render_error("huawei_login.already_linked", 409) if association&.user_id.present?

      registration_error =
        registration_settings_error
      return render_error(registration_error, 403) if registration_error.present?

      sms = validate_sms_registration
      return render_error(sms[:error], sms[:status]) if sms[:error].present?
      phone = sms[:phone]
      challenge = sms[:challenge]
      sms_token = params[:sms_registration_token].to_s

      username = params[:username].to_s.strip
      return render_error("huawei_login.username_required", 422) if username.empty?

      collected_fields = collect_user_fields
      return render_error(collected_fields[:error], 422) if collected_fields[:error].present?

      name = params[:name].to_s.strip[0...100]
      user = nil
      approved = false
      ActiveRecord::Base.transaction do
        user =
          User::Action::CreateFromVerifiedEmail.call(
            email: email,
            username: username,
            name: name.presence,
            password: SecureRandom.hex(16),
            ip_address: request.remote_ip,
          )
        raise ActiveRecord::Rollback unless user&.persisted?

        approved = !SiteSetting.must_approve_users? || user.approved?
        user.update!(approved: false, approved_by_id: nil, approved_at: nil) unless approved
        user.activate if email_verified

        # 把 App 注册页按论坛 UserField 渲染的字段写回用户自定义字段；
        # 必填校验已在 collect_user_fields 里完成。
        collected_fields[:values].each do |field_id, value|
          user.custom_fields["user_field_#{field_id}"] = value
        end
        user.save!

        DiscourseSms::Registration.complete!(
          user,
          {
            challenge_id: challenge.id,
            phone_number: phone,
            token: sms_token,
            ip_address: request.remote_ip,
            user_agent: request.user_agent.to_s.truncate(500),
          },
        )
        raise ActiveRecord::Rollback unless DiscourseSms::PhoneBinding.exists?(user_id: user.id)

        association ||=
          UserAssociatedAccount.find_or_initialize_by(provider_name: "huawei", provider_uid: subject)
        association.user = user
        association.info = (association.info || {}).merge("email" => email, "email_verified" => email_verified)
        association.last_used = Time.zone.now
        association.save!
      end

      unless user&.persisted?
        Rails.logger.warn("[huawei-login] registration failed: #{user&.errors&.full_messages&.join("; ")}")
        return render_error(registration_user_error(user), 422)
      end

      Discourse.cache.delete(registration_ticket_key(ticket))

      # 用户填写的邮箱还没有验证：创建的是 inactive 用户，发送 Discourse 标准注册确认邮件，
      # 不签发 api_key。用户点邮件里的链接后账号激活，再回 App 用华为登录。
      unless email_verified
        send_activation_email(user)
        return render json: {
                 email_confirmation_required: true,
                 email: email,
                 username: user.username,
               },
               status: :ok
      end

      if !approved
        return render json: { error: "huawei_login.pending_approval", username: user.username },
                      status: :forbidden
      end

      encrypted = HuaweiLogin::UserApiKeyIssuer.new(user: user, params: params).issue
      render json: { payload: encrypted }
    rescue HuaweiLogin::UserApiKeyIssuer::Error => e
      Rails.logger.warn("[huawei-login] API key issue failed after registration: #{e.reason}")
      render_error("huawei_login.#{e.reason}", 422)
    rescue StandardError => e
      Rails.logger.error("[huawei-login] registration failed: #{e.class}: #{e.message}")
      render_error("huawei_login.internal", 500)
    end

    private

    def native_enabled?
      SiteSetting.huawei_login_enabled? &&
        SiteSetting.huawei_login_native_enabled? &&
        allowed_client_ids.any?
    end

    def registration_enabled?
      return false unless native_enabled?
      return false unless SiteSetting.huawei_login_registration_enabled?
      return false unless defined?(DiscourseSms::Registration)
      return false unless defined?(DiscourseSms::RegistrationChallenge)
      return false unless defined?(DiscourseSms::PhoneNumber)
      return false unless defined?(DiscourseSms::PhoneBinding)
      return false unless SiteSetting.respond_to?(:sms_enabled) && SiteSetting.sms_enabled
      # 与网页注册的 sms_require_phone_on_signup 分开：App 内注册只看这个开关。
      return false unless SiteSetting.respond_to?(:sms_require_phone_on_app_signup)
      return false unless SiteSetting.sms_require_phone_on_app_signup
      return false unless DiscourseSms::Registration.respond_to?(:app_required?)

      DiscourseSms::Registration.app_required?
    rescue StandardError
      false
    end

    def ensure_native_enabled
      render_error("huawei_login.disabled", 404) unless native_enabled?
    end

    def ensure_registration_enabled
      render_error("huawei_login.registration_disabled", 404) unless registration_enabled?
    end

    # 鸿蒙填 agconnect-services.json 的 app_id；安卓填 HMS Account Kit 的 Client ID
    # （或 AGC APP ID，取决于 ID Token 的 aud）。
    def allowed_client_ids
      configured =
        Array(SiteSetting.huawei_login_native_client_ids)
          .flat_map { |value| value.to_s.split(/[,\s|]+/) }
          .map(&:strip)
          .reject(&:blank?)
      if configured.empty?
        configured = [
          SiteSetting.huawei_login_harmony_client_id,
          SiteSetting.huawei_login_android_client_id,
        ].map(&:to_s).reject(&:blank?)
      end
      configured.uniq
    end

    def valid_nonce?(nonce)
      nonce.match?(/\A[0-9a-f]{64}\z/)
    end

    def nonce_cache_key(nonce)
      "huawei_login:nonce:#{nonce}"
    end

    def token_replay_cache_key(token)
      "huawei_login:token:#{Digest::SHA256.hexdigest(token)}"
    end

    def registration_ticket_key(ticket)
      "huawei_login:registration:#{ticket}"
    end

    def send_activation_email(user)
      email_token = user.email_tokens.create!(email: user.email, scope: EmailToken.scopes[:signup])
      EmailToken.enqueue_signup_email(email_token)
    rescue StandardError => e
      Rails.logger.warn("[huawei-login] activation email failed: #{e.class}: #{e.message}")
    end

    def registration_email(payload)
      payload["email"].to_s.strip.downcase
    end

    # 信任华为 ID Token 返回的邮箱（华为侧不保证 email_verified）；有邮箱即视为已验证。
    # 这是本部署显式选择的风险口，README 已标注。
    def registration_email_verified?(payload)
      registration_email(payload).present?
    end

    # 未绑定：注册开启时给一次性票据；有华为邮箱直接标记已验证，
    # 没有邮箱则让 App 收集并走 Discourse 确认邮件。
    def render_not_linked(payload)
      email = registration_email(payload)
      email_verified = registration_email_verified?(payload)

      # 邮箱已有论坛账号：不自动关联，也不允许再建新号；让用户网页登录后绑定。
      if email.present? && User.find_by_email(email).present?
        return render json: {
                 error: "huawei_login.web_binding_required",
                 email: email,
                 registration: false,
               },
               status: :conflict
      end

      if registration_enabled?
        ticket = SecureRandom.urlsafe_base64(32)
        Discourse.cache.write(
          registration_ticket_key(ticket),
          {
            "sub" => payload["sub"].to_s,
            "email" => email,
            "email_verified" => email.present?,
          },
          expires_in: REGISTRATION_TICKET_TTL,
        )
        render json: {
                 error: "huawei_login.not_linked",
                 registration: true,
                 registration_ticket: ticket,
                 email: email,
                 email_verified: email.present?,
                 email_required: email.empty?,
                 suggested_username: suggested_username(
                   email.presence || payload["preferred_username"].to_s.presence ||
                     payload["nickname"].to_s.presence || payload["sub"].to_s,
                 ),
                 registration_fields: registration_fields,
               },
               status: :conflict
      else
        render json: {
                 error: "huawei_login.not_linked",
                 registration: false,
                 email: email,
                 email_verified: email.present?,
                 email_required: false,
               },
               status: :conflict
      end
    end

    # 论坛注册表单展示的 UserField（与 /signup 同一份数据）。App 按它渲染
    # 条款确认、文本等字段，提交时回传 user_fields[<id>]。
    def registration_fields
      UserField
        .where(show_on_signup: true)
        .order(:position)
        .map do |field|
          {
            id: field.id,
            name: field.name,
            description: field.description.to_s,
            field_type: field.field_type,
            required: field.required,
            # UserField 没有 options / max_length 列：下拉选项在 user_field_options 关联里。
            options: field.user_field_options.map(&:value),
            max_length: field.respond_to?(:max_length) ? field.max_length : nil,
          }
        end
    end

    # 校验 App 提交的 user_fields，返回 { values: { id => value } } 或 { error: ... }。
    def collect_user_fields
      raw = params[:user_fields]
      submitted =
        if raw.respond_to?(:to_unsafe_h)
          raw.to_unsafe_h
        elsif raw.respond_to?(:to_h)
          raw.to_h
        else
          {}
        end

      values = {}
      registration_fields.each do |field|
        raw_value = submitted[field[:id].to_s].to_s.strip
        value = raw_value

        if field[:field_type] == "confirm"
          value = %w[1 true on].include?(raw_value.downcase) ? "1" : "0"
          if field[:required] && value != "1"
            return { error: "huawei_login.user_field_required", field: field[:name] }
          end
        elsif field[:required] && value.blank?
          return { error: "huawei_login.user_field_required", field: field[:name] }
        end

        if field[:field_type] == "dropdown" && value.present? &&
             !Array(field[:options]).map(&:to_s).include?(value)
          return { error: "huawei_login.user_field_invalid", field: field[:name] }
        end
        if field[:max_length].to_i.positive? && value.length > field[:max_length].to_i
          return { error: "huawei_login.user_field_invalid", field: field[:name] }
        end

        values[field[:id]] = value
      end

      { values: values }
    end

    def suggested_username(base_value)
      base = base_value.to_s.split("@").first.to_s.downcase.gsub(/[^a-z0-9_.-]/, "")
      base = "huawei_user" if base.length < MIN_USERNAME_LENGTH
      base[0, SUGGESTED_USERNAME_LENGTH]
    end

    # 用户填写邮箱注册后、还没点确认邮件时，active=false；用 signup scope 的未确认
    # EmailToken 区分「邮箱未验证」和「管理员停用」。
    def unconfirmed_email?(user)
      return false unless user.respond_to?(:email_tokens)
      user.email_tokens.unconfirmed.where(scope: EmailToken.scopes[:signup]).exists?
    rescue StandardError
      false
    end

    # 论坛注册开关。返回 nil 表示允许；否则返回 huawei_login.* 错误码。
    def registration_settings_error
      return "huawei_login.registration_disabled" unless SiteSetting.allow_new_registrations
      if SiteSetting.respond_to?(:invite_only?) && SiteSetting.invite_only?
        return "huawei_login.invite_only"
      end
      if SiteSetting.respond_to?(:require_invite_code) && SiteSetting.require_invite_code
        return "huawei_login.invite_only"
      end
      if SiteSetting.respond_to?(:enable_discourse_connect) && SiteSetting.enable_discourse_connect
        return "huawei_login.discourse_connect"
      end

      nil
    end

    # 校验 discourse-sms 的注册 token；返回 { error:, status: } 或 { phone:, challenge: }。
    def validate_sms_registration
      return { error: "huawei_login.sms_unavailable", status: 422 } unless defined?(DiscourseSms::Registration)

      phone =
        DiscourseSms::PhoneNumber.normalize(
          params[:sms_phone],
          default_country_code: SiteSetting.sms_default_country_code,
        )
      return { error: "huawei_login.phone_invalid", status: 422 } if phone.blank?

      challenge = DiscourseSms::RegistrationChallenge.find_by(phone_number: phone)
      token = params[:sms_registration_token].to_s
      unless challenge&.token_valid?(token)
        return { error: "huawei_login.sms_token_invalid", status: 422 }
      end
      if DiscourseSms::PhoneBinding.exists?(phone_number: phone)
        return { error: "huawei_login.phone_taken", status: 409 }
      end

      { phone: phone, challenge: challenge }
    end

    def registration_user_error(user)
      return "huawei_login.registration_failed" if user.nil?

      errors = user.errors
      # Discourse 的用户名唯一性错误不一定用 :taken 这个 error kind（实测消息是
      # “Username 必须唯一”），所以同时看 details 与完整文案，避免误报成 username_invalid。
      username_taken =
        errors.of_kind?(:username, :taken) ||
          (errors.details[:username] || []).any? { |detail| %i[taken unique].include?(detail[:error]) } ||
          errors.full_messages_for(:username).any? do |message|
            normalized = message.to_s.downcase
            message.include?("唯一") || normalized.include?("unique") ||
              normalized.include?("taken") || normalized.include?("already been")
          end
      return "huawei_login.username_taken" if username_taken
      return "huawei_login.username_invalid" if errors.include?(:username)
      return "huawei_login.email_taken" if errors.of_kind?(:email, :taken)
      return "huawei_login.email_invalid" if errors.include?(:email)

      "huawei_login.registration_failed"
    end

    # 每个 IP 每分钟最多取 30 个 challenge；缓存不可用时只记一次、不阻断登录。
    def challenge_rate_limited?
      bucket = Time.now.to_i / 60
      key = "huawei_login:challenge_rate:#{request.remote_ip}:#{bucket}"
      count = Discourse.cache.read(key).to_i + 1
      Discourse.cache.write(key, count, expires_in: 1.minute)
      count > 30
    rescue StandardError
      false
    end

    # 每个 IP 每 10 分钟最多 20 次 create，防止被用来刷华为验签 / 签发。
    def create_rate_limited?
      bucket = Time.now.to_i / 600
      key = "huawei_login:create_rate:#{request.remote_ip}:#{bucket}"
      count = Discourse.cache.read(key).to_i + 1
      Discourse.cache.write(key, count, expires_in: 10.minutes)
      count > 20
    rescue StandardError
      false
    end

    # 每个 IP 每 10 分钟最多 10 次 register。
    def registration_rate_limited?
      bucket = Time.now.to_i / 600
      key = "huawei_login:register_rate:#{request.remote_ip}:#{bucket}"
      count = Discourse.cache.read(key).to_i + 1
      Discourse.cache.write(key, count, expires_in: 10.minutes)
      count > 10
    rescue StandardError
      false
    end

    # 同一个华为 sub 每 10 分钟最多 10 次；防止拿到有效 Token 后反复签发。
    def subject_rate_limited?(subject)
      return false if subject.empty?

      bucket = Time.now.to_i / 600
      key = "huawei_login:create_rate_subject:#{Digest::SHA256.hexdigest(subject)}:#{bucket}"
      count = Discourse.cache.read(key).to_i + 1
      Discourse.cache.write(key, count, expires_in: 10.minutes)
      count > 10
    rescue StandardError
      false
    end

    def render_error(code, status)
      render json: { error: code }, status: status
    end
  end
end
