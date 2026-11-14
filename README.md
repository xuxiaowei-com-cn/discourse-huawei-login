# Discourse 华为登录插件

这个插件允许用户使用华为账号（HUAWEI ID，Account Kit）OAuth 2.0 登录 Discourse。

- 登录入口：`/auth/huawei`
- 回调地址：`https://你的论坛域名/auth/huawei/callback`
- 身份标识：优先使用 `unionID`，没有时使用 `openID`
- 用户资料：昵称、头像（需要 `profile`），邮箱（需要 `email`）

## 安装

```shell
cd /var/www/discourse/plugins
git clone https://cnb.cool/xuxiaowei.com.cn/discourse-huawei-login.git
```

重启容器：

```shell
docker restart discourse-web-1
```

## 华为账号服务配置

### 1. 创建应用并开通 Account Kit

1. 登录 [AppGallery Connect](https://developer.huawei.com/consumer/cn/service/josp/agc/index.html)；
2. 创建项目和应用，记录 **App ID** 与 **App Secret**；
3. 在 构建 → 认证服务（或者 API 管理）中开通 **Account Kit（华为账号）**。

### 2. 配置回调地址

在华为账号服务的 OAuth 配置里填写：

```text
https://你的论坛域名/auth/huawei/callback
```

必须和 Discourse 实际回调地址完全一致，否则授权会失败。

### 3. 申请 scope

| scope | 用途 |
|---|---|
| `openid` | 登录必需，返回 `openID` / `unionID` |
| `profile` | 昵称、头像（`displayName`、`headPictureURL`） |
| `email` | 邮箱（授权页会向用户申请邮箱） |

插件默认 `openid profile`，即最小可用权限。需要邮箱时在站点设置 `huawei_login_scope` 里加 `email`，并确认应用已开通对应权限。

## Discourse 设置

后台 → 插件 → 华为登录 → 设置（或 后台 → 设置 → 登录与认证）：

| 设置 | 说明 |
|---|---|
| `huawei_login_enabled` | 总开关 |
| `huawei_login_client_id` | 华为应用 App ID |
| `huawei_login_client_secret` | 华为应用 App Secret |
| `huawei_login_scope` | 授权 scope，空格分隔多个，默认 `openid profile` |
| `huawei_login_button_title` | 登录按钮文字，默认「华为登录」 |
| `huawei_login_first_on_huawei_device` | 在华为设备上把华为登录排到所有第三方登录的首位，默认开启 |

- 总开关打开，并且 App ID / App Secret 都已填写，登录按钮才会出现。

## 华为设备上优先展示

登录页的第三方登录按钮顺序默认由 provider 注册顺序决定，华为通常排在后面。开启
`huawei_login_first_on_huawei_device`（默认开启）后：

- `assets/javascripts/discourse/initializers/huawei-login-order.js` 用 User-Agent
  识别华为系设备（`HUAWEI`、`HONOR`、`HarmonyOS`、`OpenHarmony`、`ArkWeb`、`HMSCore`），
  命中时给 `<html>` 加上 `huawei-device` 类；
- `assets/stylesheets/huawei-login.scss` 用 flex 的 `order: -1` 把
  `#login-buttons .btn-social.huawei` 排到首位。

用 CSS `order` 而不是移动 DOM，好处是登录按钮无论何时渲染都能生效，不依赖渲染时机。
非华为设备、或关闭该设置时，顺序保持 Discourse 默认。

## 登录流程

```text
点击「华为登录」
  → https://oauth-login.cloud.huawei.com/oauth2/v3/authorize
      ?response_type=code
      &access_type=offline
      &client_id=<App ID>
      &redirect_uri=.../auth/huawei/callback
      &scope=openid+profile
      &state=...
  → 回调 /auth/huawei/callback?code=...
  → POST https://oauth-login.cloud.huawei.com/oauth2/v3/token
      form: grant_type=authorization_code&code=...&client_id=...&client_secret=...&redirect_uri=...
  → POST https://account.cloud.huawei.com/rest.php?nsp_svc=GOpen.User.getInfo
      form: access_token=<user_access_token>
  → 用 unionID（或 openID）建立/关联 Discourse 账号
```

## 账号与邮箱

- 华为返回的 `unionID` 作为首选唯一标识，没有时使用 `openID`。
- 只有申请了 `email` scope 才会返回邮箱；插件不会把华为返回的邮箱当作已验证邮箱（`primary_email_verified?` 返回 `false`），因此不会用它自动关联已有账号。
- 没有邮箱时，用户首次登录会进入注册页填写并验证邮箱。

## 常见问题

**登录按钮不显示？**
确认总开关已打开，且 App ID、App Secret 都已填写。

**授权后报 `error: 1101`？**
参数或凭证错误，常见原因是 App Secret 填错、回调地址与华为后台配置不一致，日志里会有 `error_description`。

**没有昵称/头像？**
授权时没有 `profile` scope，或应用未开通该权限；检查 `huawei_login_scope`。

**没有邮箱？**
授权时没有 `email` scope，或应用未开通邮箱权限。

**日志排查**
搜索 `[huawei-login]`，插件会记录 token/userinfo 请求失败的原因（含 `error`、`sub_error`）。

## 文档

- [接入华为账号获取凭证](https://developer.huawei.com/consumer/cn/doc/HMSCore-Guides/web-get-access-token-0000001050048946)
- [获取用户级凭证](https://developer.huawei.com/consumer/cn/doc/doccenter-references/api/account-api-obtain-user-token)
- [获取华为账号用户信息（头像昵称）](https://developer.huawei.com/consumer/cn/doc/doccenter-references/api/account-api-get-user-info-get-nickname-and-avatar)

## License

[Apache License 2.0](LICENSE)
