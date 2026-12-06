# frozen_string_literal: true

module HuaweiLogin
  # 浏览器登录使用的一套华为 OAuth 应用凭证。
  #
  # 华为账号在同一个开发者账号下的不同应用返回相同的 UnionID，鸿蒙应用与安卓应用的
  # UnionID 也相同。因此浏览器登录只需要其中任意一套 Client ID / Client Secret：
  # 到底用鸿蒙那套还是安卓那套，不影响“登录的是同一个华为用户”。
  #
  # 两套都填时按站点设置 huawei_login_browser_client 选；选中的那套不完整（只填了
  # Client ID 没填 Secret）时退回另一套。两套都填不完整时浏览器登录不可用。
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

    # 当前站点实际使用的一套凭证；鸿蒙 / 安卓两套都不完整时返回 nil。
    def self.current
      ordered_platforms.each do |platform|
        credentials = for_platform(platform)
        return credentials if credentials.complete?
      end
      nil
    end

    def self.any?
      !current.nil?
    end

    # 所有完整（Client ID 与 Secret 都填了）的凭证，按 huawei_login_browser_client
    # 的优先级排序。App 原生用授权码换手机号时要逐套尝试：授权码只对签发它的
    # 那套应用有效，不能只试 current。
    def self.complete
      ordered_platforms.filter_map do |platform|
        credentials = for_platform(platform)
        credentials if credentials.complete?
      end
    end

    # 先看站点设置选中的平台，再看另一套。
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
