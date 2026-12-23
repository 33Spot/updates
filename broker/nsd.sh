#!/usr/bin/env bash
# napraw_mp4.sh — przywraca pliki MP4 uszkodzone przez uszkodz_mp4.sh
#
# Odczytuje trailer z końca pliku ([oryginalny nagłówek][rozmiar][znacznik]),
# odtwarza nagłówek i ucinа plik do oryginalnego rozmiaru.
# Efekt: plik jest identyczny (bajt w bajt) z plikiem sprzed uszkodzenia.
#
# Użycie:  ./napraw_mp4.sh film1.mp4 film2.mp4 ...
#          ./napraw_mp4.sh *.mp4

set -euo pipefail

MAGIC="MP4REV1!"       # musi być zgodne z uszkodz_mp4.sh
SIZE_LEN=20
HEADER_LEN="${HEADER_LEN:-32}"   # musi być zgodne z uszkodz_mp4.sh

usage() {
    echo "Użycie: $0 <plik.mp4> [plik2.mp4 ...]" >&2
    echo "Przywraca pliki uszkodzone przez uszkodz_mp4.sh." >&2
    exit 1
}

[ $# -ge 1 ] || usage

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

for f in "$@"; do
    if [ ! -f "$f" ]; then
        echo "POMINIĘTY (nie istnieje): $f" >&2
        continue
    fi

    size=$(( $(wc -c < "$f") ))

    if [ "$size" -lt "$trailer_len" ]; then
        echo "POMINIĘTY (za mały, brak trailera): $f" >&2
        continue
    fi

    # 1) Sprawdź znacznik na końcu pliku
    if ! tail -c "$magic_len" "$f" > "$tmp" 2>/dev/null; then
        echo "POMINIĘTY (brak prawa odczytu): $f" >&2
        continue
    fi
    if ! cmp -s "$tmp" "$magic_file"; then
        echo "POMINIĘTY (brak znacznika — plik nie jest uszkodzony przez uszkodz_mp4.sh): $f" >&2
        continue
    fi

    # 2) Odczytaj zapisany rozmiar oryginalny (20 cyfr ASCII przed znacznikiem)
    orig_size_str=$(dd if="$f" bs=1 skip=$((size - magic_len - SIZE_LEN)) \
                       count="$SIZE_LEN" status=none)
    # 10# wymusza system dziesiętny (inaczej zera wiodące = ósemkowy)
    orig_size=$(( 10#$orig_size_str ))

    expected=$((size - trailer_len))
    if [ "$orig_size" -ne "$expected" ] || [ "$orig_size" -lt "$HEADER_LEN" ]; then
        echo "BŁĄD: niespójny trailer w $f (zapisano $orig_size, oczekiwano $expected). Pomijam." >&2
        continue
    fi

    # 3) Wyciągnij oryginalny nagłówek z trailera
    if ! dd if="$f" of="$tmp" bs=1 skip="$expected" count="$HEADER_LEN" status=none; then
        echo "BŁĄD: nie udało się odczytać nagłówka z $f. Pomijam." >&2
        continue
    fi

    # 4) Ucin plik do oryginalnego rozmiaru (usuwamy trailer)
    truncate -s "$orig_size" "$f"

    # 5) Wpisz oryginalny nagłówek z powrotem na początek
    dd if="$tmp" of="$f" bs=1 conv=notrunc status=none

    final=$(( $(wc -c < "$f") ))
    echo "NAPRAWIONO: $f  (rozmiar $final)"
done

