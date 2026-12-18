(() => {
  const endpoint = "https://aicode.clients6.google.com/$rpc/google.gca.aicode.v1alpha.JetskiRemoteAgentProxyService/GetUserQuotaSummary";
  const matches = url => typeof url === "string" && url.split("?")[0] === endpoint;

  function publish(body) {
    if (typeof body === "string") body = JSON.parse(body.replace(/^\)\]\}'\s*/, ""));
    const summary = body?.[0]?.[0];
    if (!Array.isArray(summary)) return;
    const groups = Array.isArray(summary[1]) ? summary[1] : [];
    const buckets = groups.find(group => /gemini/i.test(group?.[1]))?.[0] ?? summary[0];
    if (!Array.isArray(buckets)) return;
    const windows = [];
    for (const bucket of buckets) {
      if (!Array.isArray(bucket)) continue;
      const name = bucket.slice(0, 3).join(" ");
      if (/claude|gpt/i.test(name)) continue;
      const hours = /five|5[- ]?h/i.test(name) ? 5 : /week|7d/i.test(name) ? 168 : null;
      const fraction = bucket[3];
      if (!hours || fraction == null || fraction === "" || !Number.isFinite(Number(fraction))) continue;
      const reset = bucket[5];
      const seconds = Number(Array.isArray(reset) ? reset[0] : reset?.seconds ?? reset) ||
        (typeof reset === "string" ? Date.parse(reset) / 1000 : null);
      windows.push({ hours, remaining: Number(fraction), reset: seconds || null });
    }
    if (windows.length) window.dispatchEvent(new CustomEvent("usagebar-quota", { detail: windows }));
  }

  const fetchPage = window.fetch;
  window.fetch = async function (...args) {
    const response = await fetchPage.apply(this, args);
    if (response.ok && matches(response.url)) {
      try { response.clone().text().then(publish).catch(() => {}); } catch {}
    }
    return response;
  };

  const open = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (...args) {
    const result = open.apply(this, args);
    if (matches(String(args[1]))) {
      this.addEventListener("load", function () {
        if (this.status !== 200 || !matches(this.responseURL)) return;
        try {
          const data = this.responseType === "arraybuffer" ? new TextDecoder().decode(this.response) : this.response;
          publish(data);
        } catch {}
      }, { once: true });
    }
    return result;
  };
})();
