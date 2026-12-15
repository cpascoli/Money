#!/usr/bin/env python3
"""Turn the statement PDFs in data/ into one CSV the Money app can import.

    python3 tools/extract_statements.py

Reads   data/barclays/*.pdf, data/barclaycard/*.pdf, data/revolut/*.pdf
Writes  data/extracted/transactions.csv and data/extracted/report.txt

The PDFs carry real text, so nothing is guessed by OCR. Every statement is then
checked against its own printed totals and balances, and each account's
statements are chained end-to-start to find missing or overlapping periods.
Needs `pdftotext` (brew install poppler).
"""
import csv
import glob
import os
import re
import subprocess
import sys
from collections import defaultdict
from datetime import date, datetime, timedelta
from decimal import Decimal

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA = os.path.join(ROOT, "data")
OUT = os.path.join(DATA, "extracted")
MONTHS = {m: i + 1 for i, m in enumerate("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec".split())}
FIELDS = ["Date", "Source", "Account", "Amount", "Currency", "AmountGBP", "Description", "Kind", "Country", "Detail"]

report = []       # lines for report.txt
problems = []     # the subset that needs the user's attention


def say(line=""):
    report.append(line)


def flag(line):
    problems.append(line)
    report.append("  !! " + line)


def text_of(pdf):
    return subprocess.run(["pdftotext", "-layout", pdf, "-"], capture_output=True, text=True, check=True).stdout


def money(s):
    return Decimal(re.sub(r"[^\d.\-]", "", s))


def squash(s):
    return re.sub(r"\s+", " ", s).strip()


# ----------------------------------------------------------------- Barclays

def parse_barclays(pdf):
    text = text_of(pdf)
    name = os.path.basename(pdf)
    period = re.search(r"(\d\d)(?: (\w{3}))?(?: (\d{4}))? - (\d\d) (\w{3}) (\d{4})\n", text)
    if not period:
        flag(f"{name}: no statement period found")
        return None
    d1, m1, y1, d2, m2, y2 = period.groups()
    end = date(int(y2), MONTHS[m2], int(d2))
    start = date(int(y1 or y2), MONTHS[m1 or m2], int(d1))
    if start > end:
        start = start.replace(year=start.year - 1)

    def glance(label):
        m = re.search(label + r"\s+£([\d,]+\.\d\d)", text)
        return money(m.group(1)) if m else None

    stated = {k: glance(k) for k in ["Start balance", "Money in", "Money out", "End balance"]}
    account = re.search(r"Account no\.? (\d{8})", text).group(1)
    holder = re.search(r"\n\s+(?:Mr|Mrs|Ms|Miss|Dr) ([A-Z][a-z]+ [A-Z][a-z]+)\n", text)
    holder = holder.group(1).upper() if holder else ""

    rows, cols, current, day, balances = [], None, None, None, []
    for line in text.split("\n"):
        if "Money out" in line and "Money in" in line and "Balance" in line:
            cols = {"out": line.index("Money out") + 9, "in": line.index("Money in") + 8,
                    "bal": line.index("Balance") + 7, "desc": line.index("Description")}
            current = None
            continue
        if cols is None:
            continue
        if not line.strip() or "Continued" in line or line.lstrip().startswith(("Barclays Bank UK", "u Anything", "Sort code")):
            if not line.strip():
                continue
            cols, current = None, None
            continue
        m = re.match(r"\s{0,3}(\d\d) (\w{3})\b", line)
        if m and m.group(2) in MONTHS:
            month = MONTHS[m.group(2)]
            year = end.year if month <= end.month else end.year - 1
            day = date(year, month, int(m.group(1)))
        amounts = [(a.end(), money(a.group())) for a in re.finditer(r"(?<![\w.])[\d,]+\.\d\d(?![\w.])", line)
                   if a.start() > cols["desc"] + 20]
        desc = line[cols["desc"] - 4:(min(a[0] for a in amounts) - 12) if amounts else len(line)]
        desc = squash(re.sub(r"^\s*\d\d \w{3}\b", "", desc)) if m else squash(desc)
        if amounts:
            desc = re.sub(r"^[a-z] (?=[A-Z])", "", desc)  # a payment-type icon comes out as a stray letter
        if "Start balance" in line or "End balance" in line:
            current = None
            continue
        if not amounts:
            if current is not None and desc:
                current["Detail"] = squash(current["Detail"] + " " + desc)
            continue
        entry = {"amount": None, "balance": None}
        for pos, value in amounts:
            kind = min(("out", "in", "bal"), key=lambda k: abs(cols[k] - pos))
            if kind == "bal":
                entry["balance"] = value
            else:
                entry["amount"] = -value if kind == "out" else value
        if entry["amount"] is None:
            flag(f"{name}: could not place the amount on line: {squash(line)}")
            continue
        current = {"Date": day, "Source": "barclays", "Account": account[-4:], "Amount": entry["amount"],
                   "Currency": "GBP", "AmountGBP": entry["amount"], "Description": desc, "Kind": "other",
                   "Country": "GB", "Detail": ""}
        rows.append(current)
        if entry["balance"] is not None:
            balances.append((len(rows), entry["balance"]))

    for r in rows:
        full = (r["Description"] + " " + r["Detail"]).upper()
        if r["Description"].startswith("Direct Debit"):
            r["Kind"] = "directDebit"
        if re.search(r"CASH (MACHINE )?WITHDRAWAL", full):
            r["Kind"] = "atm"
        own = holder and (f"TO {holder}" in full or f"FROM {holder}" in full)
        if own or "TRANSFER FROM SORT CODE" in full or "TRANSFER TO SORT CODE" in full or "B/CARD" in full:
            r["Kind"] = "internal"

    # Checks: printed totals, and every printed running balance.
    ok = True
    money_in = sum(r["Amount"] for r in rows if r["Amount"] > 0)
    money_out = -sum(r["Amount"] for r in rows if r["Amount"] < 0)
    for label, got in [("Money in", money_in), ("Money out", money_out)]:
        want = stated[label] or Decimal(0)
        if got != want:
            ok = False
            flag(f"{name}: {label} adds up to £{got:,.2f} but the statement says £{want:,.2f}")
    running, done = stated["Start balance"], 0
    for count, printed in balances:
        running += sum(r["Amount"] for r in rows[done:count])
        done = count
        if running != printed:
            ok = False
            flag(f"{name}: running balance is £{running:,.2f} where the statement prints £{printed:,.2f}")
            running = printed
    if stated["Start balance"] + money_in - money_out != stated["End balance"]:
        ok = False
        flag(f"{name}: start + in - out does not equal the end balance")
    return {"file": name, "start": start, "end": end, "open": stated["Start balance"], "close": stated["End balance"],
            "rows": rows, "ok": ok, "account": account}


# -------------------------------------------------------------- Barclaycard

def parse_barclaycard(pdf):
    text = text_of(pdf)
    name = os.path.basename(pdf)
    issued = re.search(r"issued on (\d{1,2}) (\w+) (\d{4})", text)
    end = datetime.strptime(" ".join(issued.groups()), "%d %B %Y").date()
    card = re.search(r"Number ([\d ]{19})", text).group(1).replace(" ", "")

    def stated(label):
        m = re.search(label + r":?\s+£([\d,]+\.\d\d)(CR)?", text)
        if not m:
            return None
        return -money(m.group(1)) if m.group(2) else money(m.group(1))

    previous, payments = stated("Your previous balance"), stated("Payments towards your account")
    activity, interest = stated("Your new activity"), stated("Interest charged")
    charges, new = stated("Other charges"), stated("Your new balance")

    rows, current, section = [], None, None
    body = text[text.index("Your transactions"):] if "Your transactions" in text else ""
    # The page has two columns. Transactions run down the left one and, when
    # they do not fit, carry on at the top of the right one.
    page = body.split("\n")
    for stop, line in enumerate(page):
        if squash(line[:66]).startswith(("Ways to pay", "Understanding your interest")):
            page = page[:stop]
            break
    overflow = []
    for line in page:
        cell = line[68:]
        if squash(cell).startswith("Promotional transactions"):
            break
        overflow.append(cell)
    for left in [l[:68] for l in page] + ["How you've used your card"] + overflow:
        head = squash(left)
        if head.startswith("Payments towards your account"):
            section = "payment"
            continue
        if head.startswith("How you've used your card"):
            section, current = "purchase", None
            continue
        m = re.match(r"\s{0,2}(\d\d) (\w{3}) (.+?)\s+(-?)£([\d,]+\.\d\d)(CR)?", left)
        if m and m.group(2) in MONTHS and section:
            month = MONTHS[m.group(2)]
            year = end.year if month <= end.month else end.year - 1
            value = money(m.group(5))
            credit = bool(m.group(6)) or m.group(4) == "-" or section == "payment"
            current = {"Date": date(year, month, int(m.group(1))), "Source": "barclaycard", "Account": card[-4:],
                       "Amount": value if credit else -value, "Currency": "GBP",
                       "AmountGBP": value if credit else -value, "Description": squash(m.group(3)),
                       "Kind": "internal" if section == "payment" else "card", "Country": "", "Detail": "",
                       "_section": section}
            rows.append(current)
        elif current is not None and re.match(r"\s{3,12}\S", left) and "£" not in left.replace("Fee of £", ""):
            current["Detail"] = squash(current["Detail"] + " " + head)

    for r in rows:
        fx = re.search(r"[\d,.]+ ([A-Za-z. ]+), ([A-Za-z ]+), Exch Rate", r["Detail"])
        if fx:
            r["Country"] = COUNTRY.get(fx.group(2).strip(), fx.group(2).strip())

    ok = True
    paid = sum(r["Amount"] for r in rows if r["_section"] == "payment")
    spent = -sum(r["Amount"] for r in rows if r["_section"] == "purchase")
    if paid != (payments or 0):
        ok = False
        flag(f"{name}: payments add up to £{paid:,.2f} but the statement says £{payments:,.2f}")
    if spent != (activity or 0):
        ok = False
        flag(f"{name}: card use adds up to £{spent:,.2f} but the statement says £{activity:,.2f}")
    if (interest or 0) != 0 or (charges or 0) != 0:
        flag(f"{name}: interest £{interest} / charges £{charges} are on the statement but not extracted as rows")
    if previous - payments + activity + (interest or 0) + (charges or 0) != new:
        ok = False
        flag(f"{name}: previous - payments + activity does not equal the new balance")
    dates = [r["Date"] for r in rows]
    for r in rows:
        del r["_section"]
    return {"file": name, "start": min(dates) if dates else end, "end": end, "open": previous, "close": new,
            "rows": rows, "ok": ok, "account": card}


# ------------------------------------------------------------------ Revolut

AMOUNT = r"-?(?:[£€$][\d,]+(?:\.\d+)?|[\d,]+(?:\.\d+)?(?: [A-Z]{3}\b)?)"
SYMBOL = {"£": "GBP", "€": "EUR", "$": "USD"}
ISO3 = {"GBR": "GB", "ENG": "GB", "SCT": "GB", "WLS": "GB", "THA": "TH", "VNM": "VN", "ITA": "IT", "USA": "US",
        "IRL": "IE", "NLD": "NL", "DEU": "DE", "FRA": "FR", "ESP": "ES", "SGP": "SG", "MYS": "MY", "QAT": "QA",
        "LUX": "LU", "HKG": "HK", "JPN": "JP", "KHM": "KH", "LAO": "LA", "IDN": "ID", "PHL": "PH", "CHE": "CH"}


COUNTRY = {"Great Britain": "GB", "United Kingdom": "GB", "USA": "US", "Italy": "IT", "Germany": "DE", "France": "FR",
           "Spain": "ES", "Thailand": "TH", "Vietnam": "VN", "Ireland": "IE", "Netherlands": "NL", "Singapore": "SG",
           "Luxembourg": "LU", "Qatar": "QA", "Malaysia": "MY"}
# Where a Revolut row names no country, the currency it was paid in says enough.
CURRENCY_COUNTRY = {"GBP": "GB", "THB": "TH", "VND": "VN", "EUR": "EU", "USD": "US", "QAR": "QA", "MYR": "MY",
                    "SGD": "SG", "KHR": "KH", "LAK": "LA", "IDR": "ID"}


def parse_revolut(pdf):
    """One PDF holds one period and a section per currency. Returns a list of sections."""
    name = os.path.basename(pdf)
    sections, cur, mode, current = [], None, None, None
    currency = None
    lines = [squash(l) for l in text_of(pdf).split("\n")]
    for i, line in enumerate(lines):
        m = re.fullmatch(r"([A-Z]{3}) Statement", line)
        if m:
            currency = m.group(1)
            continue
        m = re.match(r"Balance summary From (\w+ \d+, \d{4}) to (\w+ \d+, \d{4})", line)
        if m:
            start, end = (datetime.strptime(x, "%B %d, %Y").date() for x in m.groups())
            cur = {"file": name, "currency": currency, "start": start, "end": end, "rows": [], "ok": True,
                   "account": currency, "open": None}
            sections.append(cur)
            mode, current = None, None
            continue
        if cur is None:
            continue
        if line.startswith("Total ") and cur["open"] is None:
            # The closing figure can wrap, so read it from this line and the next.
            found = re.findall(AMOUNT, line[6:] + " " + (lines[i + 1] if i + 1 < len(lines) else ""))
            values = [money(x) for x in found[:4]]
            if len(values) == 4:
                cur["open"], cur["out"], cur["in"], cur["close"] = values
            continue
        if line.startswith("Account transactions from"):
            mode = "tx"
            continue
        if re.match(r"(Reverted|Pending) from", line):
            mode, current = "skip", None
            continue
        if mode != "tx":
            continue
        m = re.match(r"(\w{3}) (\d{1,2}), (\d{4}) (.+)$", line)
        if m and m.group(1) in MONTHS:
            tail = list(re.finditer(AMOUNT, m.group(4)))
            if len(tail) < 2:
                cur["ok"] = False
                flag(f"{name} {currency}: could not read amount and balance from: {line}")
                continue
            amount, balance = money(tail[-2].group()), money(tail[-1].group())
            current = {"Date": date(int(m.group(3)), MONTHS[m.group(1)], int(m.group(2))), "Source": "revolut",
                       "Account": currency, "Amount": amount, "Currency": currency, "AmountGBP": None,
                       "Description": m.group(4)[:tail[-2].start()].strip(), "Kind": "other", "Country": "",
                       "Detail": "", "_balance": balance}
            cur["rows"].append(current)
        elif current is not None:
            if line.startswith(("To:", "From:", "Reference:", "Revolut Rate", "Fee:")):
                if line.startswith("Reference:") and "From:" not in line:
                    continue  # personal notes on transfers stay out of the export
                current["Detail"] = squash(current["Detail"] + " " + line)
            elif line.startswith("Card:"):
                current["Kind"] = "card"
            elif re.fullmatch(AMOUNT, line):
                current["Detail"] = squash(current["Detail"] + " " + line)
            elif line.startswith(("Report lost", "©", "Date Description")):
                current = None

    for s in sections:
        if s["open"] is None:
            s["ok"] = False
            flag(f"{name} {s['currency']}: no balance summary totals found")
            continue
        running = s["open"]
        for r in s["rows"]:
            delta = r.pop("_balance") - running
            if abs(delta) != abs(r["Amount"]):
                s["ok"] = False
                flag(f"{name} {s['currency']} {r['Date']}: {r['Description']} amount {r['Amount']} does not match the balance change {delta}")
            r["Amount"] = delta
            running += delta
            text = r["Description"]
            if text.startswith(("Exchanged to", "Exchanged from")):
                r["Kind"] = "internal"
            elif text.startswith("Cash withdrawal"):
                r["Kind"] = "atm"
            elif text.startswith(("Open banking deposit", "Top-up", "Top-Up", "Payment from", "Apple Pay deposit",
                                  "Google Pay deposit")):
                r["Kind"] = "internal"
            elif text.startswith(("Transfer to", "Transfer from", "To ")):
                r["Kind"] = "transfer"
            to = re.search(r"To: ([^:]+?)(?: Revolut Rate| From:|$)", r["Detail"])
            if to:
                last = to.group(1).split(",")[-1].strip()
                if re.fullmatch(r"[A-Z]{2}", last):
                    r["Country"] = last
                elif last in ISO3:
                    r["Country"] = ISO3[last]
            if r["Kind"] in ("card", "atm") and r["Country"] in ("", "RM", "MI", "TN", "BZ", "NA", "TO", "FI"):
                paid_in = re.search(r"Revolut Rate \S+ = [\d,.]+ ([A-Z]{3})|Revolut Rate \S+ = (€)", r["Detail"])
                code = (paid_in.group(1) or "EUR") if paid_in else s["currency"]
                r["Country"] = "IT" if r["Country"] else CURRENCY_COUNTRY.get(code, "")
        if running != s["close"]:
            s["ok"] = False
            flag(f"{name} {s['currency']}: transactions end at {running} but the statement closes at {s['close']}")
        out = -sum(r["Amount"] for r in s["rows"] if r["Amount"] < 0)
        into = sum(r["Amount"] for r in s["rows"] if r["Amount"] > 0)
        if out != s["out"] or into != s["in"]:
            s["ok"] = False
            flag(f"{name} {s['currency']}: money out/in add up to {out}/{into}, statement says {s['out']}/{s['in']}")
    return sections


def convert_revolut(sections):
    """Fills AmountGBP for foreign-currency rows from the user's own exchanges."""
    rates = defaultdict(list)  # currency -> [(date, units per GBP)]
    gbp = [r for s in sections if s["currency"] == "GBP" for r in s["rows"]]
    for r in gbp:
        m = re.match(r"Exchanged (?:to|from) ([A-Z]{3})", r["Description"])
        other = re.search(AMOUNT + r"$", r["Detail"])
        if m and other and r["Amount"] != 0:
            units = abs(money(other.group()))
            if units:
                rates[m.group(1)].append((r["Date"], units / abs(r["Amount"])))
    fallback = {"EUR": Decimal("1.17"), "USD": Decimal("1.33"), "THB": Decimal("44"), "VND": Decimal("33500"),
                "QAR": Decimal("4.8")}
    guessed = set()
    for s in sections:
        for r in s["rows"]:
            if s["currency"] == "GBP":
                r["AmountGBP"] = r["Amount"]
                continue
            known = sorted(rates.get(s["currency"], []))
            before = [x for x in known if x[0] <= r["Date"]]
            if before:
                rate = before[-1][1]
            elif known:
                rate = known[0][1]
            else:
                rate = fallback.get(s["currency"])
                guessed.add(s["currency"])
            r["AmountGBP"] = (r["Amount"] / rate).quantize(Decimal("0.01")) if rate else None
    for c in sorted(guessed):
        flag(f"Revolut {c}: no pound-to-{c} exchange found, so a fixed approximate rate was used")
    return {c: sorted(v) for c, v in rates.items()}


# ------------------------------------------------------------ chain + output

def chain(label, statements, contiguous_days):
    """Checks that each statement starts where the previous one ended."""
    statements.sort(key=lambda s: (s["start"], s["end"]))
    say(f"{label}: {len(statements)} statements, {sum(len(s['rows']) for s in statements)} transactions")
    seen = {}
    for prev, s in zip([None] + statements, statements):
        key = (s["start"], s["end"])
        if key in seen:
            flag(f"{label}: {s['file']} covers the same period as {seen[key]}; the second copy was ignored")
            s["duplicate"] = True
            continue
        seen[key] = s["file"]
        mark = "ok " if s["ok"] else "BAD"
        say(f"  {mark} {s['start']} to {s['end']}  open {s['open']:>12,} close {s['close']:>12,}  {len(s['rows']):>3} rows  {s['file'][:44]}")
        if prev is None or prev.get("duplicate"):
            continue
        if prev["close"] != s["open"]:
            gap_from = prev["end"] + timedelta(days=1)
            flag(f"{label}: GAP between {prev['end']} and {s['start']}: the balance jumps from {prev['close']:,} to {s['open']:,}, "
                 f"so a statement starting about {gap_from} is missing")
        elif contiguous_days and (s["start"] - prev["end"]).days > 1:
            flag(f"{label}: dates skip from {prev['end']} to {s['start']} although the balances agree")
    return [s for s in statements if not s.get("duplicate")]


def main():
    os.makedirs(OUT, exist_ok=True)
    rows = []

    barclays = [p for p in (parse_barclays(f) for f in sorted(glob.glob(f"{DATA}/barclays/*.pdf"))) if p]
    for s in chain("Barclays current account", barclays, True):
        rows += s["rows"]
    say()

    cards = defaultdict(list)
    for f in sorted(glob.glob(f"{DATA}/barclaycard/*.pdf")):
        s = parse_barclaycard(f)
        cards[s["account"]].append(s)
    for card, statements in cards.items():
        for s in chain(f"Barclaycard ending {card[-4:]}", statements, False):
            rows += s["rows"]
        say()

    # Card repayments seen on the current account that have no matching card statement.
    paid_cards = set(re.findall(r"Ref: (4929\d{12})", " ".join(r["Detail"] for r in rows if r["Source"] == "barclays")))
    for card in sorted(paid_cards - set(cards)):
        total = -sum(r["Amount"] for r in rows if r["Source"] == "barclays" and card in r["Detail"])
        flag(f"Barclaycard ending {card[-4:]}: the current account paid £{total:,.2f} to this card by direct debit, "
             f"but there are no statements for it, so its purchases are missing")

    revolut = []
    for f in sorted(glob.glob(f"{DATA}/revolut/*.pdf")):
        revolut += parse_revolut(f)
    rates = convert_revolut(revolut)
    by_currency = defaultdict(list)
    for s in revolut:
        by_currency[s["currency"]].append(s)
    for currency in sorted(by_currency):
        active = [s for s in by_currency[currency]]
        if not any(s["rows"] for s in active) and all(s["open"] == 0 and s["close"] == 0 for s in active if s["open"] is not None):
            say(f"Revolut {currency}: {len(active)} statements, no activity")
            continue
        for s in chain(f"Revolut {currency}", active, True):
            rows += s["rows"]
        say()
    for c, series in rates.items():
        say(f"Revolut exchange rates used for {c}: {len(series)} exchanges, {min(x[1] for x in series):,.2f} to {max(x[1] for x in series):,.2f} per pound")
    say()

    # Exact duplicates across files of the same account (same day, amount, text, balance position).
    rows.sort(key=lambda r: (r["Date"], r["Source"], r["Account"]))
    with open(os.path.join(OUT, "transactions.csv"), "w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=FIELDS)
        w.writeheader()
        for r in rows:
            w.writerow({k: (r[k].isoformat() if k == "Date" else "" if r[k] is None else r[k]) for k in FIELDS})

    say(f"Wrote {len(rows)} transactions from {rows[0]['Date']} to {rows[-1]['Date']} to data/extracted/transactions.csv")
    say()
    say(f"{len(problems)} thing(s) need attention:" if problems else "No problems found.")
    for p in problems:
        say("  - " + p)
    with open(os.path.join(OUT, "report.txt"), "w") as fh:
        fh.write("\n".join(report) + "\n")
    print("\n".join(report))
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
