# Discourse 华为登录插件

这个插件允许用户使用华为账号（HUAWEI ID，Account Kit）OAuth 2.0 登录 Discourse。

- 登录入口：`/auth/huawei`
- 回调地址：`https://你的论坛域名/auth/huawei/callback`
- 身份标识：**只用 `UnionID`**（不用 `OpenID`）
- 浏览器登录凭证：鸿蒙一套、安卓一套，**填任意一套即可**
- 用户资料：昵称、头像（需要 `profile`），邮箱（需要 `email`）
- 应用内一键登录：**前提是用户已经在论坛绑定过华为账号**，见下文

## 身份标识：UnionID，不是 OpenID

同一个华为开发者账号下，同一个华为用户在不同应用里返回的 `UnionID` **相同**，`OpenID` **不同**。
鸿蒙应用和安卓应用也遵循这个规则。

因此：

- 插件只用 `UnionID` 建立 / 关联 Discourse 账号；
- `OpenID` 只放在 `extra` 里供排查，不参与登录；
- 华为没有返回 `UnionID` 时直接登录失败，**不会退回 OpenID**，否则同一个用户在不同应用 / 不同平台上会被认成多个人。

> 请确认华为账号服务里已启用 UnionID；没有 UnionID 的返回无法用于本插件。

## 浏览器登录：鸿蒙 / 安卓两套凭证，任意一套即可

浏览器登录走的是 OAuth 授权码流程，需要一套 **Web / 服务端应用**的 Client ID 与 Client Secret
（手机应用的 Client ID 不能直接当 Web 回调凭证；如果只有手机应用，请在 AGC 里确认它已配置 Web 回调地址，或另建 Web 应用）：

| 配置 | 说明 |
|--|--|
| `huawei_login_harmony_client_id` / `..._secret` | 鸿蒙 Web 应用的凭证 |
| `huawei_login_android_client_id` / `..._secret` | 安卓 Web 应用的凭证 |
| `huawei_login_browser_client` | 两套都填时优先用哪一套（`harmony` / `android`）；选中的那套不完整时自动用另一套 |

规则：

- 只填一套：直接用这一套，不需要改选择项；
- 两套都填：按 `huawei_login_browser_client` 选；如果选中的那套只填了一半，自动退回另一套；
- 两套都没填：退回旧版的 `huawei_login_client_id` / `huawei_login_client_secret`，保证老站点升级后还能登录；
- 两套各自在华为后台配置的回调地址都必须是 `https://你的论坛域名/auth/huawei/callback`，并且与实际回调完全一致。

> 两套都填时，到底用鸿蒙还是安卓的凭证，**不影响登录的是谁**：UnionID 相同的用户在两边是同一个人。

## 应用内一键登录：必须先绑定

当前插件提供的是**论坛网页登录**：

1. 用户在 App 里打开论坛授权页；
2. 在论坛页面选择「华为登录」，完成论坛登录；
3. 再授权应用的用户 API 密钥。

以后 App 接入原生 Account Kit 一键登录时，只对**已经在论坛绑定过华为账号**的用户生效：

- 已绑定：按华为 `UnionID` 找到论坛用户，签发用户 API Key；
- 未绑定：原生接口返回 `not_linked`，App 引导用户先走上面的浏览器登录 / 绑定流程。

> 当前插件的网页登录会在用户首次用华为登录时创建 / 使用华为关联的论坛账号；**把华为绑定到已有论坛账号的独立页面还没有做**。原生一键登录上线前，需要补这个绑定入口，否则老用户无法把华为绑到自己的老账号上。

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
2. 创建项目和应用（浏览器登录要用 Web / 服务端应用，或确认应用已配置 Web 回调地址），记录 **Client ID** 与 **Client Secret**；
3. 在 构建 → 认证服务（或者 API 管理）中开通 **Account Kit（华为账号）**；
4. 确认已启用 UnionID。

鸿蒙应用与安卓应用可以各建一个，也可以只建其中一个；浏览器登录只需要其中一套凭证。

### 2. 配置回调地址

在华为账号服务的 OAuth 配置里填写：

```text
https://你的论坛域名/auth/huawei/callback
```

必须和 Discourse 实际回调地址完全一致，否则授权会失败。两套凭证各自的回调地址都要配。

### 3. 申请 scope

| scope | 用途 |
|---|---|
| `openid` | 登录必需，返回 `UnionID` / `OpenID` |
| `profile` | 昵称、头像（`displayName`、`headPictureURL`） |
| `email` | 邮箱（授权页会向用户申请邮箱） |

插件默认 `openid profile`，即最小可用权限。需要邮箱时在站点设置 `huawei_login_scope` 里加 `email`，并确认应用已开通对应权限。

## Discourse 设置

后台 → 插件 → 华为登录 → 设置（或 后台 → 设置 → 登录与认证）：

| 设置 | 说明 |
|---|---|
| `huawei_login_enabled` | 总开关 |
| `huawei_login_harmony_client_id` / `..._secret` | 鸿蒙应用凭证（与安卓二选一） |
| `huawei_login_android_client_id` / `..._secret` | 安卓应用凭证（与鸿蒙二选一） |
| `huawei_login_browser_client` | 两套都填时优先用哪一套 |
| `huawei_login_client_id` / `..._secret` | 旧版单应用配置，仅在两套新配置都不完整时兜底 |
| `huawei_login_scope` | 授权 scope，空格分隔多个，默认 `openid profile` |
| `huawei_login_button_title` | 登录按钮文字，默认「华为登录」 |
| `huawei_login_first_on_huawei_device` | 在华为设备上把华为登录排到所有第三方登录的首位，默认开启 |

- 总开关打开，并且至少有一套完整的 Client ID / Secret（或旧版配置）时，登录按钮才会出现。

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
      &client_id=<鸿蒙或安卓任一 Client ID>
      &redirect_uri=.../auth/huawei/callback
      &scope=openid+profile
      &state=...
  → 回调 /auth/huawei/callback?code=...
  → POST https://oauth-login.cloud.huawei.com/oauth2/v3/token
      form: grant_type=authorization_code&code=...&client_id=...&client_secret=...&redirect_uri=...
  → POST https://account.cloud.huawei.com/rest.php?nsp_svc=GOpen.User.getInfo
      form: access_token=<user_access_token>&getNickName=1
  → 用 UnionID 建立/关联 Discourse 账号（没有 UnionID 直接失败）
```

## 账号、邮箱与绑定

- 华为返回的 `UnionID` 是唯一身份；`OpenID` 只用于排查。
- 只有申请了 `email` scope 才会返回邮箱；插件不会把华为返回的邮箱当作已验证邮箱（`primary_email_verified?` 返回 `false`），因此不会用它自动关联已有账号。
- 没有邮箱时，用户首次登录会进入注册页填写并验证邮箱。
- 应用内一键登录只对已绑定华为的论坛用户开放；未绑定时返回 `not_linked`，引导走浏览器登录 / 绑定。
- 把华为绑定到已有账号的独立页面尚未实现，见上文「应用内一键登录：必须先绑定」。

## 常见问题

**登录按钮不显示？**
确认总开关已打开，并且至少有一套完整的 Client ID / Client Secret（鸿蒙、安卓或旧版配置）。

**授权后报 `error: 1101`？**
参数或凭证错误，常见原因是 Client Secret 填错、回调地址与华为后台配置不一致，日志里会有 `error_description`。

**登录报 `huawei_union_id_missing`？**
华为没有返回 `UnionID`。确认应用已启用 UnionID；本插件不会退回 `OpenID`。

**没有昵称/头像？**
授权时没有 `profile` scope，或应用未开通该权限；检查 `huawei_login_scope`。

**没有邮箱？**
授权时没有 `email` scope，或应用未开通邮箱权限；或该华为账号本身没有邮箱。

**日志排查**
搜索 `[huawei-login]`，插件会记录 token/userinfo 请求失败的原因（含 `error`、`sub_error`）。

## 文档

- [接入华为账号获取凭证](https://developer.huawei.com/consumer/cn/doc/HMSCore-Guides/web-get-access-token-0000001050048946)
- [获取用户级凭证](https://developer.huawei.com/consumer/cn/doc/doccenter-references/api/account-api-obtain-user-token)
- [获取华为账号用户信息（头像昵称）](https://developer.huawei.com/consumer/cn/doc/doccenter-references/api/account-api-get-user-info-get-nickname-and-avatar)

## License

[Apache License 2.0](LICENSE)
