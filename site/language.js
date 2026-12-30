// Links work independently of storage and scripts.
const languages = document.querySelector(".language");
try {
  const key = "loam.help.language";
  const polish = languages.querySelector('[hreflang="pl"]');
  if (document.documentElement.lang === "en" && localStorage.getItem(key) === "pl") {
    location.replace(polish.href + location.search + location.hash);
  }

  languages.addEventListener("click", (event) => {
    const link = event.target.closest("a");
    if (link) {
      try {
        localStorage.setItem(key, link.hreflang);
      } catch {
        // Storage may be read-only.
      }
    }
  });
} catch {
  // Private browsing may disable storage.
}
