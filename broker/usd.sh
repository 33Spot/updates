#!/usr/bin/env bash
# uszkodz_mp4.sh — odwracalnie uszkadza pliki MP4
#
# Działa: zamazuje zerami pierwsze N bajtów pliku (nagłówek ftyp),
# przez co plik przestaje być odtwarzalny przez jakikolwiek odtwarzacz.
#
# Odtwarzalność: oryginalne bajty nagłówka + oryginalny rozmiar pliku
# są dopisywane na KONIEC tego samego pliku (wraz ze znacznikiem).
# Dzięki temu skrypt napraw_mp4.sh odtworzy plik identyczny bajt w bajt
# i nie jest potrzebny żaden osobny plik kopii zapasowej.
#
# Użycie:
#   ./uszkodz_mp4.sh                # tryb automatyczny: wszystkie *.mp4
#                                   # w katalogu tego skryptu i podkatalogach
#   ./uszkodz_mp4.sh film1.mp2 ...  # tylko podane pliki
# Opcje:
#   HEADER_LEN=64 ./uszkodz_mp4.sh  # więcej zamazanych bajtów (też przy naprawie)

set -euo pipefail

MAGIC="MP4REV1!"       # znacznik na końcu uszkodzonego pliku
SIZE_LEN=20            # szerokość pola z rozmiarem (cyfry ASCII)
HEADER_LEN="${HEADER_LEN:-32}"   # ile bajtów nagłówka zamazać

usage() {
    echo "Użycie: $0 [plik.mp4 ...]" >&2
    echo "  bez argumentów : przetwarza wszystkie *.mp4 w katalogu skryptu i podkatalogach" >&2
    echo "  z argumentami  : przetwarza tylko podane pliki" >&2
    exit 1
}

case "${1:-}" in -h|--help) usage ;; esac

# --- zestaw plików do przetworzenia ---
auto=0
if [ $# -ge 1 ]; then
    files=("$@")
else
    auto=1
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    files=()
    # -print0 / read -d '' : poprawne nazwy ze spacjami, polskimi znakami itp.
    while IFS= read -r -d '' f; do
        files+=("$f")
    done < <(find "$script_dir" -type f -iname '*.mp4' -print0)
    if [ "${#files[@]}" -eq 0 ]; then
        echo "Nie znaleziono plików .mp4 w: $script_dir"
        exit 0
    fi
    echo "Tryb automatyczny: znaleziono ${#files[@]} plików .mp4 w: $script_dir"
fi

magic_len=${#MAGIC}
trailer_len=$((HEADER_LEN + SIZE_LEN + magic_len))

# Pliki tymczasowe: porównujemy znacznik przez cmp (bez $(...) na danych
# binarnych — bash wycina wtedy bajty 0x00 i wypisuje ostrzeżenie).
tmp=""
magic_file=""
trap '[ -n "$tmp" ] && rm -f "$tmp"; [ -n "$magic_file" ] && rm -f "$magic_file"' EXIT
tmp=$(mktemp)
magic_file=$(mktemp)
printf '%s' "$MAGIC" > "$magic_file"

n_ok=0; n_skip=0; n_err=0

for f in "${files[@]}"; do
    if [ ! -f "$f" ]; then
        echo "POMINIĘTY (nie istnieje): $f" >&2
        n_err=$((n_err+1)); continue
    fi

    size=$(( $(wc -c < "$f") ))          # rozmiar oryginalny

    # Idempotencyja: jeśli znacznik jest już na końcu — plik jest już uszkodzony
    if [ "$size" -ge "$magic_len" ]; then
        if ! tail -c "$magic_len" "$f" > "$tmp" 2>/dev/null; then
            echo "POMINIĘTY (brak prawa odczytu): $f" >&2
            n_err=$((n_err+1)); continue
        fi
        if cmp -s "$tmp" "$magic_file"; then
            [ "$auto" -eq 1 ] || echo "Już uszkodzony, pomijam: $f"
            n_skip=$((n_skip+1)); continue
        fi
    fi

    # Plik musi zmieścić nagłówek + nasz trailer
    if [ "$size" -lt $((trailer_len + HEADER_LEN)) ]; then
        echo "POMINIĘTY (za mały): $f" >&2
        n_err=$((n_err+1)); continue
    fi

    # 1) Zapisz oryginalne bajty nagłówka do pliku tymczasowego
    if ! dd if="$f" of="$tmp" bs=1 count="$HEADER_LEN" status=none 2>/dev/null; then
        echo "POMINIĘTY (błąd odczytu nagłówka): $f" >&2
        n_err=$((n_err+1)); continue
    fi
    if [ "$(wc -c < "$tmp")" -ne "$HEADER_LEN" ]; then
        echo "POMINIĘTY (za mały nagłówek): $f" >&2
        n_err=$((n_err+1)); continue
    fi

    # 2) Dopisz trailer na końcu: [oryginalny nagłówek][rozmiar ASCII][znacznik]
    cat "$tmp" >> "$f"
    printf '%020d' "$size" >> "$f"
    printf '%s' "$MAGIC"   >> "$f"

    # 3) Zamazuj nagłówek zerami — plik staje się nieodtwarzalny
    dd if=/dev/zero of="$f" bs=1 count="$HEADER_LEN" conv=notrunc status=none

    new_size=$(( $(wc -c < "$f") ))
    echo "USZKODZONO: $f  (nagłówek $HEADER_LEN bajtów zamazany, rozmiar $size → $new_size)"
    n_ok=$((n_ok+1))
done

echo "Gotowe: uszkodzono $n_ok, pominięto $n_skip, błędy $n_err"

