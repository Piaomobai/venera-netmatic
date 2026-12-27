# JavaScript API

**简体中文** | [English](js_api.en.md)

## 概览

JavaScript API 是一组供漫画源与应用交互的函数。

除返回 Promise 的函数外，其余函数都同步返回结果。应用没有提供 `URL`、`atob`、`TextDecoder`、`clearTimeout` 等浏览器全局对象，请使用本文列出的函数。

API 包含以下部分：

- [Convert](#convert)
- [Network](#network)
- [Html](#html)
- [UI](#ui)
- [Utils](#utils)
- [Types](#types)

## Convert

Convert 是一组在不同类型之间转换数据的函数。

### `Convert.encodeUtf8(str: string): ArrayBuffer`

把字符串转换为 ArrayBuffer（UTF-8 编码）。

### `Convert.decodeUtf8(value: ArrayBuffer): string`

把 ArrayBuffer 转换为字符串（UTF-8 解码）。

### `Convert.encodeGbk(str: string): ArrayBuffer`

把字符串转换为 ArrayBuffer（GBK 编码）。

### `Convert.decodeGbk(value: ArrayBuffer): string`

把 ArrayBuffer 转换为字符串（GBK 解码）。

### `Convert.encodeBase64(value: ArrayBuffer): string`

把 ArrayBuffer 转换为 base64 字符串。

### `Convert.decodeBase64(value: string): ArrayBuffer`

把 base64 字符串转换为 ArrayBuffer。

### `Convert.md5(value: ArrayBuffer): ArrayBuffer`

计算 ArrayBuffer 的 MD5 哈希。

### `Convert.sha1(value: ArrayBuffer): ArrayBuffer`

计算 ArrayBuffer 的 SHA-1 哈希。

### `Convert.sha256(value: ArrayBuffer): ArrayBuffer`

计算 ArrayBuffer 的 SHA-256 哈希。

### `Convert.sha512(value: ArrayBuffer): ArrayBuffer`

计算 ArrayBuffer 的 SHA-512 哈希。

### `Convert.hmac(key: ArrayBuffer, value: ArrayBuffer, hash: string): ArrayBuffer`

计算 ArrayBuffer 的 HMAC。`hash` 可以是 `md5`、`sha1`、`sha256` 或 `sha512`。

### `Convert.hmacString(key: ArrayBuffer, value: ArrayBuffer, hash: string): string`

计算 ArrayBuffer 的 HMAC，并返回十六进制字符串。`hash` 的取值同上。

AES 函数不处理填充：数据长度必须是 16 字节的整数倍，加密前需自行补齐，解密后需自行去除填充。CFB 和 OFB 的 `blockSize` 以字节为单位，通常为 16。

### `Convert.encryptAesEcb(value: ArrayBuffer, key: ArrayBuffer): ArrayBuffer`

用 AES ECB 模式加密 ArrayBuffer。

### `Convert.decryptAesEcb(value: ArrayBuffer, key: ArrayBuffer): ArrayBuffer`

用 AES ECB 模式解密 ArrayBuffer。

### `Convert.encryptAesCbc(value: ArrayBuffer, key: ArrayBuffer, iv: ArrayBuffer): ArrayBuffer`

用 AES CBC 模式加密 ArrayBuffer。

### `Convert.decryptAesCbc(value: ArrayBuffer, key: ArrayBuffer, iv: ArrayBuffer): ArrayBuffer`

用 AES CBC 模式解密 ArrayBuffer。

### `Convert.encryptAesCfb(value: ArrayBuffer, key: ArrayBuffer, iv: ArrayBuffer, blockSize: number): ArrayBuffer`

用 AES CFB 模式加密 ArrayBuffer。

### `Convert.decryptAesCfb(value: ArrayBuffer, key: ArrayBuffer, iv: ArrayBuffer, blockSize: number): ArrayBuffer`

用 AES CFB 模式解密 ArrayBuffer。

### `Convert.encryptAesOfb(value: ArrayBuffer, key: ArrayBuffer, blockSize: number): ArrayBuffer`

用 AES OFB 模式加密 ArrayBuffer。不接受 `iv` 参数。

### `Convert.decryptAesOfb(value: ArrayBuffer, key: ArrayBuffer, blockSize: number): ArrayBuffer`

用 AES OFB 模式解密 ArrayBuffer。不接受 `iv` 参数。

### `Convert.decryptRsa(value: ArrayBuffer, key: string): ArrayBuffer`

用 RSA（PKCS#1 v1.5 填充）解密 ArrayBuffer。`key` 是 PKCS#8 私钥的 base64 字符串，不含 `-----BEGIN…` 首尾行。

### `Convert.hexEncode(value: ArrayBuffer): string`

把 ArrayBuffer 转换为十六进制字符串。

## Network

Network 是一组发送网络请求和管理网络资源的函数。

网络错误（例如超时或无法连接）会抛出异常；HTTP 错误状态码不会，需自行检查 `status`。脚本只抛出类似 `Invalid status code: 210` 的错误（以状态码结尾）时，如果该响应是带 `message` 字段的 JSON，应用会把网站的说明附在错误后面。

### `Network.fetchBytes(method: string, url: string, headers: object, data: ArrayBuffer): Promise<{status: number, headers: object, body: ArrayBuffer}>`

发送网络请求，以 ArrayBuffer 返回响应。

### `Network.sendRequest(method: string, url: string, headers: object, data: ArrayBuffer): Promise<{status: number, headers: object, body: string}>`

发送网络请求，以字符串返回响应。

### `Network.get(url: string, headers: object): Promise<{status: number, headers: object, body: string}>`

发送 GET 请求，以字符串返回响应。

### `Network.post(url: string, headers: object, data: ArrayBuffer): Promise<{status: number, headers: object, body: string}>`

发送 POST 请求，以字符串返回响应。

### `Network.put(url: string, headers: object, data: ArrayBuffer): Promise<{status: number, headers: object, body: string}>`

发送 PUT 请求，以字符串返回响应。

### `Network.delete(url: string, headers: object): Promise<{status: number, headers: object, body: string}>`

发送 DELETE 请求，以字符串返回响应。

### `Network.patch(url: string, headers: object, data: ArrayBuffer): Promise<{status: number, headers: object, body: string}>`

发送 PATCH 请求，以字符串返回响应。

### `Network.setCookies(url: string, cookies: Cookie[]): void`

为指定 URL 设置 Cookie。

### `Network.getCookies(url: string): Cookie[]`

获取指定 URL 的 Cookie。

### `Network.deleteCookies(url: string): void`

删除指定 URL 的 Cookie。2.8.7 起也可以只传主机名，例如 `example.com`。

2.8.7 起，漫画源通过 `Network` 和 `fetch` 使用的 Cookie 会记在该漫画源名下，在界面或 Headless 中登出时自动清除。

### `fetch`

`fetch` 函数是 `Network.fetchBytes` 的封装，用法与浏览器中的 `fetch` 相似：`fetch(url, {method, headers, body})`。返回的对象包含 `ok`、`status`、`headers`、`arrayBuffer()`、`text()` 和 `json()`；`headers` 是普通对象，`statusText` 总是空字符串。

## Html

用于解析 HTML 的 API。

### `new HtmlDocument(html: string): HtmlDocument`

用 HTML 字符串创建 HtmlDocument 对象。

### `HtmlDocument.querySelector(selector: string): HtmlElement | null`

查找第一个匹配选择器的元素，没有匹配时返回 null。

### `HtmlDocument.querySelectorAll(selector: string): HtmlElement[]`

查找所有匹配选择器的元素。

### `HtmlDocument.getElementById(id: string): HtmlElement | null`

查找指定 id 的元素，不存在时返回 null。

### `HtmlDocument.dispose(): void`

释放 HtmlDocument 对象。用完后应调用，否则文档会一直占用内存。

### `HtmlElement.querySelector(selector: string): HtmlElement | null`

查找第一个匹配选择器的元素，没有匹配时返回 null。

### `HtmlElement.querySelectorAll(selector: string): HtmlElement[]`

查找所有匹配选择器的元素。

### `get HtmlElement.text(): string`

获取元素的文本内容。

### `get HtmlElement.attributes(): object`

获取元素的属性。

### `get HtmlElement.children(): HtmlElement[]`

获取子元素。

### `get HtmlElement.nodes(): HtmlNode[]`

获取子节点。

### `get HtmlElement.parent(): HtmlElement | null`

获取父元素。

### `get HtmlElement.innerHTML(): string`

获取内部 HTML。

### `get HtmlElement.classNames(): string[]`

获取类名。

### `get HtmlElement.id(): string`

获取 id，没有时为空字符串。

### `get HtmlElement.localName(): string`

获取本地名称（标签名）。

### `get HtmlElement.previousElementSibling(): HtmlElement | null`

获取前一个同级元素。

### `get HtmlElement.nextElementSibling(): HtmlElement | null`

获取后一个同级元素。

### `get HtmlNode.type(): string`

获取节点类型（"text"、"element"、"comment"、"document"、"unknown"）。

### `HtmlNode.toElement(): HtmlElement | null`

把节点转换为元素，节点不是元素时返回 null。App 2.8.6 及更早版本总是返回 null。

### `get HtmlNode.text(): string`

获取节点的文本内容。

## UI

### `UI.showMessage(message: string): void`

显示一条消息。

### `UI.showDialog(title: string, content: string, actions: {text: string, callback: () => void | Promise<void>, style: "text"|"filled"|"danger"}[]): void`

显示对话框。点击任一操作都会关闭对话框。回调返回 Promise 时，按钮会显示加载状态，直到 Promise 完成。

### `UI.launchUrl(url: string): void`

用外部浏览器打开 URL，只支持 http 和 https。

### `UI.showLoading(onCancel: () => void | null | undefined): number`

显示加载对话框，返回可传给 `UI.cancelLoading` 的编号。未提供 `onCancel` 时，用户无法取消。

### `UI.cancelLoading(id: number): void`

关闭加载对话框。

### `UI.showInputDialog(title: string, validator?: (string) => string | null | undefined, image?: string | ArrayBuffer): Promise<string | null>`

显示输入对话框。`validator` 返回字符串时，对话框会显示该错误信息。`image` 是要显示的图片地址或图片数据，例如验证码。用户取消时结果为 null。

### `UI.showSelectDialog(title: string, options: string[], initialIndex?: number): Promise<number | null>`

显示选择对话框，结果为所选项的索引，用户取消时为 null。

## Utils

### `createUuid(): string`

生成基于时间的 UUID。

### `randomInt(min: number, max: number): number`

生成 min 与 max 之间的随机整数，包含 min，不包含 max。

### `randomDouble(min: number, max: number): number`

生成 min 与 max 之间的随机浮点数。

### console

把日志写入应用日志，可在“设置 → 应用 → 日志”中查看。只提供 `console.log`、`console.warn` 和 `console.error`，每次只接受一个参数。

### `setTimeout(callback: () => void, delay: number): void`

在 `delay` 毫秒后执行 `callback`。没有返回值，无法取消。

### `setInterval(callback: () => void, delay: number): {cancel: () => void}`

立即执行一次 `callback`，之后每隔 `delay` 毫秒执行一次。调用返回对象的 `cancel()` 停止。

### `setClipboard(text: string): Promise<void>`

把文字写入剪贴板。

### `getClipboard(): Promise<string | null>`

读取剪贴板中的文字。

### `compute(func: string, ...args: any[]): Promise<any>`

在后台线程中执行函数，避免耗时计算卡住界面。`func` 是一段结果为函数的 JS 代码字符串，`args` 会依次传给该函数。函数无法访问漫画源中的变量，超过 2 分钟会失败。

```javascript
let sum = await compute('(a, b) => a + b', 1, 2)
```

### `APP`

- `APP.version`：应用版本，例如 `2.8.6`；
- `APP.locale`：当前语言，格式为 `语言_地区`，例如 `zh_CN`。只会是中文或英文，其他系统语言按 `en_US` 返回；
- `APP.platform`：运行平台，取值为 `android`、`ios`、`windows`、`macos` 或 `linux`。

## Types

### `Cookie`

```javascript
/**
 * 创建 Cookie 对象。
 * @param name {string}
 * @param value {string}
 * @param domain {string}
 * @constructor
 */
function Cookie({name, value, domain}) {
    this.name = name;
    this.value = value;
    this.domain = domain;
}
```

### `Comic`

```javascript
/**
 * 创建漫画对象
 * @param id {string}
 * @param title {string}
 * @param subtitle {string}
 * @param subTitle {string} - 与 subtitle 相同
 * @param cover {string}
 * @param tags {string[]}
 * @param description {string}
 * @param maxPage {number?}
 * @param language {string?}
 * @param favoriteId {string?} - 仅当漫画来自收藏页时设置
 * @param stars {number?} - 0-5，浮点数
 * @constructor
 */
function Comic({id, title, subtitle, subTitle, cover, tags, description, maxPage, language, favoriteId, stars}) {
    this.id = id;
    this.title = title;
    this.subtitle = subtitle;
    this.subTitle = subTitle;
    this.cover = cover;
    this.tags = tags;
    this.description = description;
    this.maxPage = maxPage;
    this.language = language;
    this.favoriteId = favoriteId;
    this.stars = stars;
}
```

### `ComicDetails`

```javascript
/**
 * 创建漫画详情对象
 * @param title {string}
 * @param subtitle {string}
 * @param subTitle {string} - 与 subtitle 相同
 * @param cover {string}
 * @param description {string?}
 * @param tags {Map<string, string[]> | {} | null | undefined}
 * @param chapters {Map<string, string> | {} | null | undefined} - 键为章节 ID，值为章节标题。章节分组时，键为分组名称，值为该分组的章节 ID 到标题的映射
 * @param isFavorite {boolean | null | undefined} - 收藏状态。漫画源支持多个收藏夹时应为 null
 * @param subId {string?} - 传给评论 API 的参数
 * @param thumbnails {string[]?} - 缩略图有多页时设为 null，并用 `loadThumbnails` API 加载
 * @param recommend {Comic[]?} - 相关漫画
 * @param commentCount {number?}
 * @param likesCount {number?}
 * @param isLiked {boolean?}
 * @param uploader {string?}
 * @param updateTime {string?}
 * @param uploadTime {string?}
 * @param url {string?}
 * @param stars {number?} - 0-5，浮点数
 * @param maxPage {number?}
 * @param comments {Comment[]?}- `自 1.0.7 起` 应用会在详情页显示评论
 * @constructor
 */
function ComicDetails({title, subtitle, subTitle, cover, description, tags, chapters, isFavorite, subId, thumbnails, recommend, commentCount, likesCount, isLiked, uploader, updateTime, uploadTime, url, stars, maxPage, comments}) {
    this.title = title;
    this.subtitle = subtitle ?? subTitle;
    this.cover = cover;
    this.description = description;
    this.tags = tags;
    this.chapters = chapters;
    this.isFavorite = isFavorite;
    this.subId = subId;
    this.thumbnails = thumbnails;
    this.recommend = recommend;
    this.commentCount = commentCount;
    this.likesCount = likesCount;
    this.isLiked = isLiked;
    this.uploader = uploader;
    this.updateTime = updateTime;
    this.uploadTime = uploadTime;
    this.url = url;
    this.stars = stars;
    this.maxPage = maxPage;
    this.comments = comments;
}
```

### `Comment`

```javascript
/**
 * 创建评论对象
 * @param userName {string}
 * @param avatar {string?}
 * @param content {string}
 * @param time {string?}
 * @param replyCount {number?}
 * @param id {string?}
 * @param isLiked {boolean?}
 * @param score {number?}
 * @param voteStatus {number?} - 1：赞成，-1：反对，0：未投票
 * @constructor
 */
function Comment({userName, avatar, content, time, replyCount, id, isLiked, score, voteStatus}) {
    this.userName = userName;
    this.avatar = avatar;
    this.content = content;
    this.time = time;
    this.replyCount = replyCount;
    this.id = id;
    this.isLiked = isLiked;
    this.score = score;
    this.voteStatus = voteStatus;
}
```

### `ImageLoadingConfig`

```javascript
/**
 * 创建图片加载配置
 * @param url {string?}
 * @param method {string?} - HTTP 方法，大写
 * @param data {any} - 请求数据，可以为 null
 * @param headers {Object?} - 请求头
 * @param onResponse {((ArrayBuffer) => ArrayBuffer)?} - 修改响应数据
 * @param modifyImage {string?}
 *  一段 JS 脚本字符串。
 *  脚本会在新的 Isolate 中执行。
 *  脚本中应定义名为 `modifyImage` 的函数，它只接收一个 [Image] 参数，并返回一个 [Image]。
 * @param onLoadFailed {(() => ImageLoadingConfig)?} - 图片加载失败时调用
 * @constructor
 * @since 1.0.5
 *
 * 为兼容旧版本，请不要使用构造函数，而是直接创建带这些属性的对象。
 */
function ImageLoadingConfig({url, method, data, headers, onResponse, modifyImage, onLoadFailed}) {
    this.url = url;
    this.method = method;
    this.data = data;
    this.headers = headers;
    this.onResponse = onResponse;
    this.modifyImage = modifyImage;
    this.onLoadFailed = onLoadFailed;
}
```

### `Image`

只能在 `ImageLoadingConfig.modifyImage` 脚本中使用，常用于还原被打乱的图片。

- `image.width`、`image.height`：宽和高，单位为像素；
- `image.copyRange(x, y, width, height): Image | null`：复制一块区域；
- `image.copyAndRotate90(): Image | null`：复制并旋转 90 度；
- `image.fillImageAt(x, y, image2): void`：把 `image2` 画到 (x, y)；
- `image.fillImageRangeAt(x, y, image2, srcX, srcY, width, height): void`：把 `image2` 的一块区域画到 (x, y)；
- `Image.empty(width, height): Image`：创建空白图片。

下面的例子把上下两半对调：

```javascript
function modifyImage(image) {
    let half = Math.floor(image.height / 2)
    let result = Image.empty(image.width, image.height)
    result.fillImageRangeAt(0, 0, image, 0, half, image.width, image.height - half)
    result.fillImageRangeAt(0, image.height - half, image, 0, 0, image.width, half)
    return result
}
```

### `ComicSource`

```javascript
class ComicSource {
    name = ""

    key = ""

    version = ""

    minAppVersion = ""

    url = ""

    /**
     * 按键读取数据
     * @param {string} dataKey
     * @returns {any}
     */
    loadData(dataKey) {
        return sendMessage({
            method: 'load_data',
            key: this.key,
            data_key: dataKey
        })
    }

    /**
     * 按键读取设置
     * @param key {string}
     * @returns {any}
     */
    loadSetting(key) {
        return sendMessage({
            method: 'load_setting',
            key: this.key,
            setting_key: key
        })
    }

    /**
     * 保存数据
     * @param {string} dataKey
     * @param data
     */
    saveData(dataKey, data) {
        return sendMessage({
            method: 'save_data',
            key: this.key,
            data_key: dataKey,
            data: data
        })
    }

    /**
     * 删除数据
     * @param {string} dataKey
     */
    deleteData(dataKey) {
        return sendMessage({
            method: 'delete_data',
            key: this.key,
            data_key: dataKey,
        })
    }

    /**
     *
     * @returns {boolean}
     */
    get isLogged() {
        return sendMessage({
            method: 'isLogged',
            key: this.key,
        });
    }

    translation = {}

    /**
     * 用 translation 中当前语言的内容翻译字符串，没有对应翻译时返回原文。
     * @param key {string}
     * @returns {string}
     */
    translate(key) {
        let locale = APP.locale;
        return this.translation[locale]?.[key] ?? key;
    }

    init() { }

    static sources = {}
}
```
