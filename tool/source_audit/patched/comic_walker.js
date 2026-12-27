class ComicWalker extends ComicSource {
  name = "カドコミ";
  key = "comic_walker";
  version = "1.0.2";
  minAppVersion = "1.6.0";
  url =
    "https://cdn.jsdelivr.net/gh/venera-app/venera-configs@main/comic_walker.js";

  api_key = "ytBrdQ2ZYdRQguqEusVLxQVUgakNnVht";

  latestVersion = "1.7.1";

  api_base = "https://mobileapp.comic-walker.com";

  get headers() {
    const headers = {
      "X-API-Environment-Key": this.api_key,
      "User-Agent": `BookWalkerApp/${this.latestVersion} (Android 13)`,
      "Host": "mobileapp.comic-walker.com",
      "Content-Type": "application/json"
    };
    const token = this.loadData("token");
    if (token) {
      headers["Authorization"] = `Bearer ${token}`;
    }
    return headers;
  }

  // 直接调用 Network，不走 request()：换 token 失败时只报错，不能再触发换 token。
  async refreshToken() {
    const headers = this.headers;
    // 旧 token 不能带进换 token 的请求。
    delete headers["Authorization"];
    const res = await Network.post(`${this.api_base}/v1/users`, headers);
    let token;
    try {
      token = JSON.parse(res.body).resources.access_token;
    } catch (_) {
      // 下面统一报错
    }
    if (!token) {
      this.deleteData("token");
      throw new Error(`カドコミ token request failed: HTTP ${res.status}`);
    }
    this.saveData("token", token);
    return token;
  }

  // 多个请求同时发现 token 失效时，只换一次。
  renewToken() {
    if (!this.pendingToken) {
      this.pendingToken = this.refreshToken().finally(() => {
        this.pendingToken = null;
      });
    }
    return this.pendingToken;
  }

  async send(url, method, data) {
    if (method === "GET") {
      return await Network.get(url, this.headers);
    } else if (method === "POST") {
      return await Network.post(url, this.headers, data);
    }
    throw new Error(`Unsupported method: ${method}`);
  }

  parseResponse(response) {
    try {
      return JSON.parse(response.body);
    } catch (_) {
      throw new Error(`カドコミ request failed: HTTP ${response.status}`);
    }
  }

  // 每个请求最多换一次 token、重试一次。
  async request(url, method = "GET", data) {
    if (!this.loadData("token")) await this.renewToken();
    let response = await this.send(url, method, data);
    if (response.status === 204) return response;
    let body = response.status === 401 ? null : this.parseResponse(response);
    if (
      response.status === 401 ||
      body.code === "invalid_request_parameter" ||
      body.code === "unauthorized"
    ) {
      await this.renewToken();
      response = await this.send(url, method, data);
      if (response.status === 204) return response;
      body = this.parseResponse(response);
    }
    // 成功的响应里也可能有 code 字段（作品编号），只能看状态码。
    if (response.status >= 400) {
      throw new Error(
        `カドコミ request failed: HTTP ${response.status} ${body.code || ""} ${body.message || ""}`,
      );
    }
    return body;
  }

  async init() {
    const itunes_api = "https://itunes.apple.com/lookup?bundleId=jp.co.bookwalker.cwapp.ios&country=jp";

    try {
      const resp = await Network.get(itunes_api);
      if (resp.status == 200) {
        // lookup 接口的版本号在 results[0] 里。
        const version = JSON.parse(resp.body).results?.[0]?.version;
        if (version) this.latestVersion = version;
      }
    } catch (_) {
      // 查不到版本号时用内置值。
    }

    try {
      await this.renewToken();
    } catch (_) {
      // The anonymous token service may be temporarily unavailable.
      // Defer the failure until a request actually needs authentication.
    }
  }

  explore = [
    {
      title: "カドコミ",
      type: "singlePageWithMultiPart",
      load: async () => {
        const res = await this.request(
          `${this.api_base}/v2/screens/home`,
        );

        const result = {};

        const newArrivals = res.resources.new_arrival_comics.map((item) =>
          new Comic({
            id: item.id,
            title: item.title,
            cover: item.thumbnail_1x1 || "",
            tags: item.comic_labels?.map((l) => l.name) || [],
          }),
        );
        result["今日の更新"] = newArrivals;

        const attention = res.resources.attention_comics.map((item) =>
          new Comic({
            id: item.comic_id,
            title: item.title,
            cover: item.image_url || "",
            tags: item.comic_labels?.map((l) => l.name) || [],
          }),
        );
        result["注目作品"] = attention;

        for (const pickup of res.resources.pickup_comics) {
            const comics = pickup.comics.map((item) =>
                new Comic({
                    id: item.id,
                    title: item.title,
                    cover: item.thumbnail_1x1 || "",
                    tags: item.comic_labels?.map((l) => l.name) || [],
                }),
            );
            result[pickup.name] = comics;
        }

        const newSerialization = res.resources.new_serialization_comics.map((item) =>
            new Comic({
                id: item.id,
                title: item.title,
                cover: item.thumbnail_1x1 || "",
                tags: item.comic_labels?.map((l) => l.name) || [],
            }),
        );
        result["新連載"] = newSerialization;


        return result;
      },
    },
  ];

  search = {
    load: async (keyword, _, page) => {
      const res = await this.request(
        `${this.api_base}/v1/search/comics?keyword=${
          encodeURIComponent(keyword)
        }&limit=20&offset=${(page - 1) * 20}`,
      );

      const comics = res.resources.map((item) =>
        new Comic({
          id: item.id,
          title: item.title,
          cover: item.thumbnail_1x1 || "",
          tags: [
            ...(item.authors?.map((a) => a.name) || []),
            ...(item.comic_labels?.map((l) => l.name) || []),
          ],
        })
      );
      const pageInfo = {
        hasNextPage: res.resources.length === 20,
        endCursor: null,
      };

      return {
        comics,
        maxPage: pageInfo.hasNextPage ? (page || 1) + 1 : (page || 1),
        endCursor: pageInfo.endCursor,
      };
    },
  };

  comic = {
    loadInfo: async (id) => {
      const res = await this.request(
        `${this.api_base}/v2/screens/comics/${id}`,
      );
      const detail = res.resources.detail;

      const totalCount = res.resources.episode_total_count || 0;
      let episodes = { resources: [] };
      for (let offset = 0; offset < totalCount; offset += 100) {
        const chunk = await this.request(
          `${this.api_base}/v1/comics/${id}/episodes?offset=${offset}&limit=100&sort=asc`,
        );
        episodes.resources.push(...(chunk.resources || []));
      }

      const tags = new Map();

      if (detail.authors) {
        detail.authors.forEach((a) => {
          if (!tags.has(a.role)) tags.set(a.role, []);
          tags.get(a.role).push(a.name);
        });
      }

      if (detail.comic_labels) {
        detail.comic_labels.forEach((l) => {
          if (!tags.has("Labels")) tags.set("Labels", []);
          tags.get("Labels").push(l.name);
        });
      }

      if (detail.tags) {
        detail.tags.forEach((t) => {
          if (!tags.has(t.type)) tags.set(t.type, []);
          tags.get(t.type).push(t.name);
        });
      }

      const chapters = new Map();
      for (const ep of episodes.resources) {
        let canRent = false;
        const plans = (ep.plans || []).filter((plan) =>
      plan.type !== "paid"
        );
        if (Array.isArray(plans) && plans.length > 0) {
      canRent = true;
        }
        const title = canRent ? ep.title : `❌ ${ep.title}`;
        chapters.set(ep.id, title);
      }

      return new ComicDetails({
        title: detail.title,
        subtitle: detail.authors?.map((a) => a.name).join("・") || "",
        cover: detail.thumbnail_1x1 || "",
        description: detail.story?.replace(/<br\s*\/?>/gi, "\n") || "",
        tags,
        chapters,
        updateTime: detail.next_update_at,
        url: detail.share_url,
        maxPage: totalCount,
      });
    },

    loadEp: async (comicId, epId) => {
      let detail = await this.request(
        `${this.api_base}/v1/episodes/${epId}`,
      );
      const plans = (detail.plans || []).filter((plan) =>
        // plan.type !== "daily_video_free" &&
        plan.type !== "paid"
      );
      if (
        !Array.isArray(plans) ||
        plans.length === 0
      ) {
        throw new Error("No available rental plans after filtering");
      }
      const freePlan = plans.find((plan) => plan.type === "free");
      let rentalError = null;
      if (!freePlan) {
        const plan = plans[randomInt(0, plans.length - 1)];
        try {
          await this.request(
            `${this.api_base}/v1/users/me/rental_episodes`,
            "POST",
            { episode_id: epId, reading_method: plan.type },
          );
        } catch (e) {
          // 已经租借过的章节再租一次也会报错，先试着打开。
          rentalError = e;
        }
      }
      let res;
      try {
        res = await this.request(
          `${this.api_base}/v1/screens/comics/${comicId}/episodes/${epId}/viewer`,
        );
      } catch (e) {
        throw rentalError || e;
      }
      const manuscripts = res.resources.manuscripts || [];
      return {
        images: manuscripts.map((m) =>
          `${m.drm_image_url}&drm_hash=${m.drm_hash}`
        ),
      };
    },

    onImageLoad: (url) => {
      let drm_hash = null;
      let cleanUrl = url;
      const drmHashMatch = url.match(/[?&]drm_hash=([^&]+)/);
      if (drmHashMatch) {
        drm_hash = decodeURIComponent(drmHashMatch[1]);
        cleanUrl = url.replace(/([?&])drm_hash=[^&]+(&)?/, (match, p1, p2) => {
          if (p2) return p1;
          return "";
        }).replace(/[?&]$/, "");
      }
      cleanUrl = cleanUrl.replace(/([?&])weight=[^&]+(&)?/, (match, p1, p2) => {
        if (p2) return p1;
        return "";
      }).replace(/[?&]$/, "");

      cleanUrl = cleanUrl.replace(/([?&])height=[^&]+(&)?/, (match, p1, p2) => {
        if (p2) return p1;
        return "";
      }).replace(/[?&]$/, "");

      if (drm_hash.length < 2) {
        throw new Error(
          "drm_hash must be at least 2 characters long",
        );
      }
      var version = drm_hash.slice(0, 2);
      if (version !== "01") {
        throw new Error("Unsupported version: " + version);
      }
      var key_part = drm_hash.slice(2);
      if (key_part.length < 16) {
        throw new Error(
          "Key part must be 16 characters long (8 hex numbers)",
        );
      }
      var key = [];
      for (var i = 0; i < 8; i++) {
        key.push(parseInt(key_part.slice(i * 2, i * 2 + 2), 16));
      }

      const keyArray = key;
      const onResponseScript = `
        function onResponse(buffer) {
          var key = [${keyArray.join(',')}];
          var view = new Uint8Array(buffer);
          for (var i = 0; i < view.length; i++) {
        view[i] ^= key[i % key.length];
          }
          return buffer;
        }
        onResponse;
      `;
      return {
        url: cleanUrl,
        // 图片在 cdn.comic-walker.com，不能带接口的 Host 和 token。
        headers: { "User-Agent": this.headers["User-Agent"] },
        onResponse: async (buffer)  => {
          return await compute(onResponseScript, buffer);
        }
      };
    },

    onClickTag: (namespace, tag) => {
      if (
        namespace === "漫画" || namespace === "原作" ||
        namespace === "キャラクター原案" || namespace === "著者"
      ) {
        return {
          action: "search",
          keyword: tag,
          param: null,
        };
      }
      throw "未支持此类Tag检索";
    },
  };
}
