// The download is always the newest release, so nothing here changes from version to version. What the newest one is called and
// its checksum are looked up for show. Without an answer the page simply doesn't name a version.
(() => {
  const file = "https://github.com/darshan260802/spaceleap/releases/latest/download/Spaceleap.dmg";
  const isMac = /Mac/.test(navigator.platform) && navigator.maxTouchPoints < 2;
  document.querySelectorAll("a.get").forEach((link) => {
    if (link.id === "real" || !isMac) return;
    // Starts the download and shows how to install it. Phones only get the steps.
    link.addEventListener("click", () => { document.querySelector("#install").scrollIntoView({ behavior: matchMedia("(prefers-reduced-motion: reduce)").matches ? "auto" : "smooth" }); });
    link.href = file;
  });
  fetch("https://api.github.com/repos/darshan260802/spaceleap/releases/latest").then((reply) => reply.ok ? reply.json() : null).then((release) => {
    const asset = release?.assets?.find((one) => one.name === "Spaceleap.dmg");
    if (!asset) return;
    const show = (name, text) => document.querySelectorAll(`[data-release="${name}"]`).forEach((el) => { el.textContent = text; });
    show("version", " " + release.tag_name.replace(/^v/, ""));
    show("size", `${Math.round(asset.size / 1e6)} MB. `);
    if (asset.digest?.startsWith("sha256:")) { show("checksum", asset.digest.slice(7)); document.querySelectorAll("[data-release-check]").forEach((el) => { el.hidden = false; }); }
  }).catch(() => {});
})();
