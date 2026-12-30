const split = document.querySelector(".split input");
const currency = document.documentElement.lang === "pl" ? "PLN" : "USD";
const money = new Intl.NumberFormat(document.documentElement.lang, {
  style: "currency",
  currency,
  maximumFractionDigits: 0,
  minimumFractionDigits: 0,
});

function showShares() {
  const mine = split.valueAsNumber;
  const hers = Number(split.dataset.total) - mine;
  document.getElementById("mine").textContent = money.format(mine);
  document.getElementById("hers").textContent = money.format(hers);
  split.setAttribute("aria-valuetext", money.format(mine));
}
split.addEventListener("input", showShares);
showShares();
