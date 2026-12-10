const extension = globalThis.browser ?? globalThis.chrome;
const form = document.querySelector("form");
const portInput = form.elements.namedItem("port");
const tokenInput = form.elements.namedItem("token");
const status = document.querySelector("output");

extension.storage.local.get(["port", "token"]).then(({ port, token }) => {
  portInput.value = port ?? 43127;
  tokenInput.value = token ?? "";
});

form.addEventListener("submit", async (event) => {
  event.preventDefault();
  try {
    await extension.storage.local.set({
      port: portInput.valueAsNumber,
      token: tokenInput.value.trim().toLowerCase(),
    });
    status.textContent = "Pairing saved. Focus a web tab to send its URL.";
  } catch {
    status.textContent = "Could not save pairing.";
  }
});
