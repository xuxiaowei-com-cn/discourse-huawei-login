# frozen_string_literal: true

module HuaweiLogin
  # 浏览器登录使用的一套华为 OAuth 应用凭证。
  #
  # 华为账号在同一个开发者账号下的不同应用返回相同的 UnionID，鸿蒙应用与安卓应用的
  # UnionID 也相同。因此浏览器登录只需要其中任意一套 Client ID / Client Secret：
  # 到底用鸿蒙那套还是安卓那套，不影响“登录的是同一个华为用户”。
  #
  # 两套都填时按站点设置 huawei_login_browser_client 选；选中的那套不完整（只填了
  # Client ID 没填 Secret）时退回另一套。两套都没填时退回旧的单应用配置，保证老站点
  # 升级插件后不会突然不能登录。
  class Credentials
    SUPPORTED_PLATFORMS = %w[harmony android].freeze

    attr_reader :platform, :client_id, :client_secret

    def initialize(platform, client_id, client_secret)
      @platform = platform.to_s
      @client_id = client_id.to_s
      @client_secret = client_secret.to_s
    end

    def complete?
      @client_id.present? && @client_secret.present?
    end

    # 当前站点实际使用的一套凭证；一套都不完整时返回 nil。
    def self.current
      ordered_platforms.each do |platform|
        credentials = for_platform(platform)
        return credentials if credentials.complete?
      end

      legacy = new("legacy", SiteSetting.huawei_login_client_id, SiteSetting.huawei_login_client_secret)
      legacy.complete? ? legacy : nil
    end

    def self.any?
      !current.nil?
    end

    # 先看站点设置选中的平台，再看另一套；两套都没填时 current 会退回 legacy。
    def self.ordered_platforms
      preferred = SiteSetting.huawei_login_browser_client.to_s
      preferred = "harmony" unless SUPPORTED_PLATFORMS.include?(preferred)
      [preferred, (SUPPORTED_PLATFORMS - [preferred]).first]
    end

    def self.for_platform(platform)
      case platform
      when "harmony"
        new(
          platform,
          SiteSetting.huawei_login_harmony_client_id,
          SiteSetting.huawei_login_harmony_client_secret,
        )
      when "android"
        new(
          platform,
          SiteSetting.huawei_login_android_client_id,
          SiteSetting.huawei_login_android_client_secret,
        )
      else
        new(platform, "", "")
      end
    end
  end
end
