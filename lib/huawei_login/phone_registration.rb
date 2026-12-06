# frozen_string_literal: true

require "securerandom"

module HuaweiLogin
  # 未注册时用华为返回的手机号自动建 Discourse 账号。
  #
  # 手机号是华为（运营商）验证过的，所以可以直接建一个「邮箱已验证」的账号；
  # 邮箱按下面的顺序取：
  #   1. 华为 email scope 返回的邮箱（未被其他账号占用、格式合法）
  #   2. 手机号合成邮箱 <手机号>@<huawei_login_phone_email_domain>
  # 默认域名 163.com：它是真实邮箱域名，不是保留占位域名，Discourse 会真的
  # 尝试向该地址投递邮件，详见 README「邮箱规则」。
  #
  # 用户名不使用手机号（否则等于把手机号公开在帖子里），优先用华为昵称。
  class PhoneRegistration
    DEFAULT_EMAIL_DOMAIN = "163.com"
    EMAIL_DOMAIN_PATTERN =
      /\A[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+\z/
    MAX_NAME_LENGTH = 100
    MAX_EMAIL_LENGTH = 254

    class << self
      def enabled?
        SiteSetting.huawei_login_enabled? && SiteSetting.huawei_login_phone_enabled? &&
          SiteSetting.huawei_login_phone_auto_register?
      end

      # 站点是否允许新账号注册；邀请制、全局邀请码、DiscourseConnect 都优先于插件设置。
      def registration_allowed?
        SiteSetting.allow_new_registrations && !SiteSetting.invite_only? &&
          !SiteSetting.require_invite_code && !SiteSetting.enable_discourse_connect
      end

      def available?
        enabled? && registration_allowed?
      end

      def register!(phone:, union_id:, profile: {})
        new(phone: phone, union_id: union_id, profile: profile).register!
      end

      # 华为 userinfo → 注册用的资料
      def profile_from_raw(raw)
        return {} unless raw.respond_to?(:[])

        name = raw["displayName"] || raw["display_name"]
        {
          name: name,
          nickname: name,
          email: raw["email"],
          avatar_url: raw["headPictureURL"] || raw["head_picture_url"],
        }
      end

      # 把华为 UnionID 关联到刚建好的账号（已有其他用户关联时不覆盖）。
      def link!(user:, union_id:, phone:, info: {})
        association =
          UserAssociatedAccount.find_or_initialize_by(
            provider_name: "huawei",
            provider_uid: union_id.to_s,
          )
        if association.user_id.present? && association.user_id != user.id
          return association
        end

        association.user = user
        association.info = (info || {}).to_h.stringify_keys.merge("phone" => phone).compact
        association.last_used = Time.zone.now
        association.save!
        association
      end

      # <手机号>@<域名>：手机号带国际区号（8613800138000），保证不同国家不撞号。
      def synthetic_email(phone)
        domain = SiteSetting.huawei_login_phone_email_domain.to_s.strip.downcase
        domain = DEFAULT_EMAIL_DOMAIN if domain.length > 253
        domain = DEFAULT_EMAIL_DOMAIN unless domain.match?(EMAIL_DOMAIN_PATTERN)

        "#{Phone.email_local_part(phone)}@#{domain}"
      end
    end

    def initialize(phone:, union_id:, profile: {})
      @phone = phone.to_s
      @union_id = union_id.to_s
      @profile = (profile || {}).to_h.with_indifferent_access
    end

    def register!
      return nil unless self.class.enabled?
      return nil unless Phone.valid?(@phone)
      return nil unless self.class.registration_allowed?

      if (existing = existing_user_for_phone)
        log_info("手机号已有账号，直接关联：#{Phone.mask(@phone)}")
        store_phone(existing)
        return existing
      end

      email = preferred_email
      return nil if email.blank?

      username = suggested_username
      return nil if username.blank?

      user = create_user(email: email, username: username)
      return nil if user.nil? || !user.persisted?

      activate(user)
      store_phone(user)
      log_info("已用手机号自动注册：user_id=#{user.id} phone=#{Phone.mask(@phone)}")
      user
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => e
      # 并发注册（同一个手机号同时点两次）或用户名 / 邮箱冲突：
      # 返回 nil，交回 Discourse 标准注册页，不要 500。
      log_warn("手机号自动注册失败：#{e.class}: #{e.message}")
      nil
    rescue StandardError => e
      log_warn("手机号自动注册异常：#{e.class}: #{e.message}")
      nil
    end

    private

    # 同一个手机号之前自动注册过（但关联记录丢了）时，直接复用这个账号。
    # 合成邮箱有索引，先查；首次注册用了华为邮箱时，再用华为邮箱 + 手机号自定义字段确认。
    def existing_user_for_phone
      user = User.find_by_email(self.class.synthetic_email(@phone))
      user ||= user_with_huawei_email_and_phone
      return nil if user.nil?
      return user if @union_id.blank?

      association = UserAssociatedAccount.find_by(provider_name: "huawei", user_id: user.id)
      if association && association.provider_uid.present? && association.provider_uid != @union_id
        return nil
      end

      user
    end

    def user_with_huawei_email_and_phone
      huawei_email = @profile[:email].to_s.strip.downcase
      return nil if huawei_email.blank? || !Email.is_valid?(huawei_email)

      user = User.find_by_email(huawei_email)
      return nil if user.nil?

      user.custom_fields["huawei_phone"] == @phone ? user : nil
    end

    def preferred_email
      huawei_email = @profile[:email].to_s.strip.downcase
      if huawei_email.present? && huawei_email.length <= MAX_EMAIL_LENGTH &&
           Email.is_valid?(huawei_email) && User.find_by_email(huawei_email).nil?
        return huawei_email
      end

      self.class.synthetic_email(@phone)
    end

    def display_name
      name = @profile[:name].to_s.strip
      return nil if name.empty?
      # 华为没有昵称时 displayName 可能是匿名化手机号（138******00），不要当名字。
      return nil if name.match?(Phone::MASKED)
      return nil if name == @profile[:email].to_s.strip

      name[0, MAX_NAME_LENGTH]
    end

    def suggested_username
      fallback = "hw_#{Phone.digits(@phone)[-4, 4]}"
      fallback = "hw" if fallback == "hw_"

      UserNameSuggester.suggest(display_name, @profile[:nickname], @profile[:email], fallback)
    end

    def create_user(email:, username:)
      if defined?(User::Action::CreateFromVerifiedEmail)
        User::Action::CreateFromVerifiedEmail.call(
          email: email,
          username: username,
          name: display_name,
          password: SecureRandom.hex(32),
        )
      else
        user = User.new(
          email: email,
          username: username,
          name: display_name,
          password: SecureRandom.hex(32),
          active: false,
        )
        user.save ? user : nil
      end
    end

    def activate(user)
      return if user.active?

      user.activate
    rescue StandardError => e
      log_warn("激活自动注册账号失败：#{e.class}: #{e.message}")
    end

    def store_phone(user)
      return if user.nil? || user.custom_fields["huawei_phone"] == @phone

      user.custom_fields["huawei_phone"] = @phone
      user.save_custom_fields
    rescue StandardError => e
      log_warn("保存手机号失败：#{e.class}: #{e.message}")
    end

    def log_warn(message)
      Rails.logger.warn("[huawei-login] #{message}")
    rescue StandardError
      nil
    end

    def log_info(message)
      Rails.logger.info("[huawei-login] #{message}")
    rescue StandardError
      nil
    end
  end
end
