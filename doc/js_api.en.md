# Javascript API

[简体中文](js_api.md) | **English**

## Overview

The Javascript API is a set of functions that used to interact application.

Functions return their result synchronously unless they return a Promise. Browser globals such as `URL`, `atob`, `TextDecoder` and `clearTimeout` are not available; use the functions listed here.

There are following parts in the API:
- [Convert](#convert)
- [Network](#network)
- [Html](#html)
- [UI](#ui)
- [Utils](#utils)
- [Types](#types)


## Convert

Convert is a set of functions that used to convert data between different types.

### `Convert.encodeUtf8(str: string): ArrayBuffer`

Convert a string to an ArrayBuffer.

### `Convert.decodeUtf8(value: ArrayBuffer): string`

Convert an ArrayBuffer to a string (UTF-8).

### `Convert.encodeGbk(str: string): ArrayBuffer`

Convert a string to an ArrayBuffer (GBK).

### `Convert.decodeGbk(value: ArrayBuffer): string`

Convert an ArrayBuffer to a string (GBK).

### `Convert.encodeBase64(value: ArrayBuffer): string`

Convert an ArrayBuffer to a base64 string.

### `Convert.decodeBase64(value: string): ArrayBuffer`

Convert a base64 string to an ArrayBuffer.

### `Convert.md5(value: ArrayBuffer): ArrayBuffer`

Calculate the md5 hash of an ArrayBuffer.

### `Convert.sha1(value: ArrayBuffer): ArrayBuffer`

Calculate the sha1 hash of an ArrayBuffer.

### `Convert.sha256(value: ArrayBuffer): ArrayBuffer`

Calculate the sha256 hash of an ArrayBuffer.

### `Convert.sha512(value: ArrayBuffer): ArrayBuffer`

Calculate the sha512 hash of an ArrayBuffer.

### `Convert.hmac(key: ArrayBuffer, value: ArrayBuffer, hash: string): ArrayBuffer`

Calculate the hmac hash of an ArrayBuffer. `hash` is `md5`, `sha1`, `sha256` or `sha512`.

### `Convert.hmacString(key: ArrayBuffer, value: ArrayBuffer, hash: string): string`

Calculate the hmac hash of an ArrayBuffer and return a hex string. `hash` takes the same values as above.

The AES functions do not handle padding: the data length must be a multiple of 16 bytes, so pad the data before encrypting and strip the padding after decrypting. `blockSize` for CFB and OFB is in bytes, usually 16.

### `Convert.encryptAesEcb(value: ArrayBuffer, key: ArrayBuffer): ArrayBuffer`

Encrypt an ArrayBuffer with AES ECB mode.

### `Convert.decryptAesEcb(value: ArrayBuffer, key: ArrayBuffer): ArrayBuffer`

Decrypt an ArrayBuffer with AES ECB mode.

### `Convert.encryptAesCbc(value: ArrayBuffer, key: ArrayBuffer, iv: ArrayBuffer): ArrayBuffer`

Encrypt an ArrayBuffer with AES CBC mode.

### `Convert.decryptAesCbc(value: ArrayBuffer, key: ArrayBuffer, iv: ArrayBuffer): ArrayBuffer`

Decrypt an ArrayBuffer with AES CBC mode.

### `Convert.encryptAesCfb(value: ArrayBuffer, key: ArrayBuffer, iv: ArrayBuffer, blockSize: number): ArrayBuffer`

Encrypt an ArrayBuffer with AES CFB mode.

### `Convert.decryptAesCfb(value: ArrayBuffer, key: ArrayBuffer, iv: ArrayBuffer, blockSize: number): ArrayBuffer`

Decrypt an ArrayBuffer with AES CFB mode.

### `Convert.encryptAesOfb(value: ArrayBuffer, key: ArrayBuffer, blockSize: number): ArrayBuffer`

Encrypt an ArrayBuffer with AES OFB mode. It takes no `iv`.

### `Convert.decryptAesOfb(value: ArrayBuffer, key: ArrayBuffer, blockSize: number): ArrayBuffer`

Decrypt an ArrayBuffer with AES OFB mode. It takes no `iv`.

### `Convert.decryptRsa(value: ArrayBuffer, key: string): ArrayBuffer`

Decrypt an ArrayBuffer with RSA (PKCS#1 v1.5 padding). `key` is a PKCS#8 private key as a base64 string, without the `-----BEGIN…` header and footer lines.

### `Convert.hexEncode(value: ArrayBuffer): string`

Convert an ArrayBuffer to a hex string.

## Network

Network is a set of functions that used to send network requests and manage network resources.

Network failures such as a timeout or a refused connection throw. HTTP error status codes do not, so check `status` yourself. When a script's error only names the status, such as `Invalid status code: 210` (ending in the code), and that response was JSON with a `message` field, the app adds the website's words to the error.

### `Network.fetchBytes(method: string, url: string, headers: object, data: ArrayBuffer): Promise<{status: number, headers: object, body: ArrayBuffer}>`

Send a network request and return the response as an ArrayBuffer.

### `Network.sendRequest(method: string, url: string, headers: object, data: ArrayBuffer): Promise<{status: number, headers: object, body: string}>`

Send a network request and return the response as a string.

### `Network.get(url: string, headers: object): Promise<{status: number, headers: object, body: string}>`

Send a GET request and return the response as a string.

### `Network.post(url: string, headers: object, data: ArrayBuffer): Promise<{status: number, headers: object, body: string}>`

Send a POST request and return the response as a string.

### `Network.put(url: string, headers: object, data: ArrayBuffer): Promise<{status: number, headers: object, body: string}>`

Send a PUT request and return the response as a string.

### `Network.delete(url: string, headers: object): Promise<{status: number, headers: object, body: string}>`

Send a DELETE request and return the response as a string.

### `Network.patch(url: string, headers: object, data: ArrayBuffer): Promise<{status: number, headers: object, body: string}>`

Send a PATCH request and return the response as a string.

### `Network.setCookies(url: string, cookies: Cookie[]): void`

Set cookies for a specific url.

### `Network.getCookies(url: string): Cookie[]`

Get cookies for a specific url.

### `Network.deleteCookies(url: string): void`

Delete cookies for a specific url. Since 2.8.7 a bare host such as `example.com` also works.

Since 2.8.7, cookies a source uses through `Network` and `fetch` are recorded under that source and cleared when the user logs out in the interface or through Headless.

### `fetch`

The fetch function is a wrapper of the `Network.fetchBytes` function, similar to the `fetch` function in the browser: `fetch(url, {method, headers, body})`. The returned object has `ok`, `status`, `headers`, `arrayBuffer()`, `text()` and `json()`. `headers` is a plain object, and `statusText` is always an empty string.

## Html

Api for parsing HTML.

### `new HtmlDocument(html: string): HtmlDocument`

Create a HtmlDocument object from a html string.

### `HtmlDocument.querySelector(selector: string): HtmlElement | null`

Find the first element that matches the selector. Returns null if there is no match.

### `HtmlDocument.querySelectorAll(selector: string): HtmlElement[]`

Find all elements that match the selector.

### `HtmlDocument.getElementById(id: string): HtmlElement | null`

Find the element with the id. Returns null if it does not exist.

### `HtmlDocument.dispose(): void`

Dispose the HtmlDocument object. Call it when you are done, otherwise the document stays in memory.

### `HtmlElement.querySelector(selector: string): HtmlElement | null`

Find the first element that matches the selector. Returns null if there is no match.

### `HtmlElement.querySelectorAll(selector: string): HtmlElement[]`

Find all elements that match the selector.

### `get HtmlElement.text(): string`

Get the text content of the element.

### `get HtmlElement.attributes(): object`

Get the attributes of the element.

### `get HtmlElement.children(): HtmlElement[]`

Get the children

### `get HtmlElement.nodes(): HtmlNode[]`

Get the child nodes

### `get HtmlElement.parent(): HtmlElement | null`

Get the parent element

### `get HtmlElement.innerHTML(): string`

Get the inner html

### `get HtmlElement.classNames(): string[]`

Get the class names

### `get HtmlElement.id(): string`

Get the id. Empty string if there is none.

### `get HtmlElement.localName(): string`

Get the local name

### `get HtmlElement.previousElementSibling(): HtmlElement | null`

Get the previous sibling

### `get HtmlElement.nextElementSibling(): HtmlElement | null`

Get the next sibling

### `get HtmlNode.type(): string`

Get the node type ("text", "element", "comment", "document", "unknown")

### `HtmlNode.toElement(): HtmlElement | null`

Convert the node to an element. Returns null if the node is not an element. App 2.8.6 and earlier always return null.

### `get HtmlNode.text(): string`

Get the text content of the node

## UI

### `UI.showMessage(message: string): void`

Show a message.

### `UI.showDialog(title: string, content: string, actions: {text: string, callback: () => void | Promise<void>, style: "text"|"filled"|"danger"}[]): void`

Show a dialog. Any action will close the dialog. If a callback returns a Promise, the button shows a loading indicator until it settles.

### `UI.launchUrl(url: string): void`

Open a url in external browser. Only http and https are supported.

### `UI.showLoading(onCancel: () => void | null | undefined): number`

Show a loading dialog and return a number to pass to `UI.cancelLoading`. Without `onCancel`, the user cannot cancel it.

### `UI.cancelLoading(id: number): void`

Cancel a loading dialog.

### `UI.showInputDialog(title: string, validator?: (string) => string | null | undefined, image?: string | ArrayBuffer): Promise<string | null>`

Show an input dialog. If `validator` returns a string, the dialog shows it as an error. `image` is an image url or image data to show, such as a captcha. The result is null if the user cancels.

### `UI.showSelectDialog(title: string, options: string[], initialIndex?: number): Promise<number | null>`

Show a select dialog. The result is the selected index, or null if the user cancels.

## Utils

### `createUuid(): string`

create a time-based uuid.

### `randomInt(min: number, max: number): number`

Generate a random integer between min (included) and max (excluded).

### `randomDouble(min: number, max: number): number`

Generate a random double between min and max.

### console

Write to the application log, shown in "Settings → App → Logs". Only `console.log`, `console.warn` and `console.error` are available, and each takes a single argument.

### `setTimeout(callback: () => void, delay: number): void`

Run `callback` after `delay` milliseconds. It returns nothing and cannot be cancelled.

### `setInterval(callback: () => void, delay: number): {cancel: () => void}`

Run `callback` once immediately, then every `delay` milliseconds. Call `cancel()` on the returned object to stop it.

### `setClipboard(text: string): Promise<void>`

Set the clipboard text.

### `getClipboard(): Promise<string | null>`

Get the clipboard text.

### `compute(func: string, ...args: any[]): Promise<any>`

Run a function in a background thread, so that a slow computation does not block the interface. `func` is a string of JS code that evaluates to a function, and `args` are passed to it in order. The function cannot access variables of the source, and fails after 2 minutes.

```javascript
let sum = await compute('(a, b) => a + b', 1, 2)
```

### `APP`

- `APP.version`: the app version, such as `2.8.6`;
- `APP.locale`: the current language as `language_REGION`, such as `en_US`. It is always Chinese or English; any other system language is reported as `en_US`;
- `APP.platform`: `android`, `ios`, `windows`, `macos` or `linux`.

## Types

### `Cookie`

```javascript
/**
 * Create a cookie object.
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
 * Create a comic object
 * @param id {string}
 * @param title {string}
 * @param subtitle {string}
 * @param subTitle {string} - equal to subtitle
 * @param cover {string}
 * @param tags {string[]}
 * @param description {string}
 * @param maxPage {number?}
 * @param language {string?}
 * @param favoriteId {string?} - Only set this field if the comic is from favorites page
 * @param stars {number?} - 0-5, double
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
 * Create a comic details object
 * @param title {string}
 * @param subtitle {string}
 * @param subTitle {string} - equal to subtitle
 * @param cover {string}
 * @param description {string?}
 * @param tags {Map<string, string[]> | {} | null | undefined}
 * @param chapters {Map<string, string> | {} | null | undefined} - key: chapter id, value: chapter title. For grouped chapters, key: group name, value: a map of chapter id to chapter title
 * @param isFavorite {boolean | null | undefined} - favorite status. If the comic source supports multiple folders, this field should be null
 * @param subId {string?} - a param which is passed to comments api
 * @param thumbnails {string[]?} - for multiple page thumbnails, set this to null, and use `loadThumbnails` api to load thumbnails
 * @param recommend {Comic[]?} - related comics
 * @param commentCount {number?}
 * @param likesCount {number?}
 * @param isLiked {boolean?}
 * @param uploader {string?}
 * @param updateTime {string?}
 * @param uploadTime {string?}
 * @param url {string?}
 * @param stars {number?} - 0-5, double
 * @param maxPage {number?}
 * @param comments {Comment[]?}- `since 1.0.7` App will display comments in the details page.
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
 * Create a comment object
 * @param userName {string}
 * @param avatar {string?}
 * @param content {string}
 * @param time {string?}
 * @param replyCount {number?}
 * @param id {string?}
 * @param isLiked {boolean?}
 * @param score {number?}
 * @param voteStatus {number?} - 1: upvote, -1: downvote, 0: none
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
 * Create image loading config
 * @param url {string?}
 * @param method {string?} - http method, uppercase
 * @param data {any} - request data, may be null
 * @param headers {Object?} - request headers
 * @param onResponse {((ArrayBuffer) => ArrayBuffer)?} - modify response data
 * @param modifyImage {string?}
 *  A js script string.
 *  The script will be executed in a new Isolate.
 *  A function named `modifyImage` should be defined in the script, which receives an [Image] as the only argument, and returns an [Image]..
 * @param onLoadFailed {(() => ImageLoadingConfig)?} - called when the image loading failed
 * @constructor
 * @since 1.0.5
 *
 * To keep the compatibility with the old version, do not use the constructor. Consider creating a new object with the properties directly.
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

Only available in the `ImageLoadingConfig.modifyImage` script. It is often used to restore scrambled images.

- `image.width`, `image.height`: size in pixels;
- `image.copyRange(x, y, width, height): Image | null`: copy a region;
- `image.copyAndRotate90(): Image | null`: copy and rotate by 90 degrees;
- `image.fillImageAt(x, y, image2): void`: draw `image2` at (x, y);
- `image.fillImageRangeAt(x, y, image2, srcX, srcY, width, height): void`: draw a region of `image2` at (x, y);
- `Image.empty(width, height): Image`: create a blank image.

This example swaps the top and bottom halves:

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
     * load data with its key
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
     * load a setting with its key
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
     * save data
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
     * delete data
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
     * Translate a string with the current locale using `translation`. Returns the string itself if there is no translation.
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
