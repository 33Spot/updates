#!/usr/bin/env bash
# napraw_mp4.sh — przywraca pliki MP4 uszkodzone przez uszkodz_mp4.sh
#
# Odczytuje trailer z końca pliku ([oryginalny nagłówek][rozmiar][znacznik]),
# odtwarza nagłówek i ucinа plik do oryginalnego rozmiaru.
# Efekt: plik jest identyczny (bajt w bajt) z plikiem sprzed uszkodzenia.
#
# Użycie:
#   ./napraw_mp4.sh                 # tryb automatyczny: wszystkie *.mp4
#                                   # w katalogu tego skryptu i podkatalogach
#                                   # (naprawia tylko te ze znacznikiem)
#   ./napraw_mp4.sh film1.mp4 ...   # tylko podane pliki

set -euo pipefail

MAGIC="MP4REV1!"       # musi być zgodne z uszkodz_mp4.sh
SIZE_LEN=20
HEADER_LEN="${HEADER_LEN:-32}"   # musi być zgodne z uszkodz_mp4.sh

usage() {
    echo "Użycie: $0 [plik.mp4 ...]" >&2
    echo "  bez argumentów : naprawia wszystkie *.mp4 w katalogu skryptu i podkatalogach" >&2
    echo "                  (tylko te uszkodzone przez uszkodz_mp4.sh — reszta pomijana po cichu)" >&2
    echo "  z argumentami  : naprawia tylko podane pliki" >&2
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

# Pliki tymczasowe: znacznik porównujemy przez cmp (bez $(...) na binarnych
# danych — bash wycina wtedy bajty 0x00 i wypisuje ostrzeżenie).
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

    size=$(( $(wc -c < "$f") ))

    if [ "$size" -lt "$trailer_len" ]; then
        echo "POMINIĘTY (za mały, brak trailera): $f" >&2
        n_err=$((n_err+1)); continue
    fi

    # 1) Sprawdź znacznik na końcu pliku
    if ! tail -c "$magic_len" "$f" > "$tmp" 2>/dev/null; then
        echo "POMINIĘTY (brak prawa odczytu): $f" >&2
        n_err=$((n_err+1)); continue
    fi
    if ! cmp -s "$tmp" "$magic_file"; then
        # w trybie automatycznym pomijamy po cichu (to zwykły, nienaruszony plik)
        if [ "$auto" -eq 0 ]; then
            echo "POMINIĘTY (brak znacznika — plik nie jest uszkodzony przez uszkodz_mp4.sh): $f" >&2
        fi
        n_skip=$((n_skip+1)); continue
    fi

    # 2) Odczytaj zapisany rozmiar oryginalny (20 cyfr ASCII przed znacznikiem)
    orig_size_str=$(dd if="$f" bs=1 skip=$((size - magic_len - SIZE_LEN)) \
                       count="$SIZE_LEN" status=none)
    # 10# wymusza system dziesiętny (inaczej zera wiodące = ósemkowy)
    orig_size=$(( 10#$orig_size_str ))

    expected=$((size - trailer_len))
    if [ "$orig_size" -ne "$expected" ] || [ "$orig_size" -lt "$HEADER_LEN" ]; then
        echo "BŁĄD: niespójny trailer w $f (zapisano $orig_size, oczekiwano $expected). Pomijam." >&2
        n_err=$((n_err+1)); continue
    fi

    # 3) Wyciągnij oryginalny nagłówek z trailera
    if ! dd if="$f" of="$tmp" bs=1 skip="$expected" count="$HEADER_LEN" status=none; then
        echo "BŁĄD: nie udało się odczytać nagłówka z $f. Pomijam." >&2
        n_err=$((n_err+1)); continue
    fi

    # 4) Ucin plik do oryginalnego rozmiaru (usuwamy trailer)
    truncate -s "$orig_size" "$f"

    # 5) Wpisz oryginalny nagłówek z powrotem na początek
    dd if="$tmp" of="$f" bs=1 conv=notrunc status=none

    final=$(( $(wc -c < "$f") ))
    echo "NAPRAWIONO: $f  (rozmiar $final)"
    n_ok=$((n_ok+1))
done

echo "Gotowe: naprawiono $n_ok, pominięto $n_skip, błędy $n_err"

