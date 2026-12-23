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
# Użycie:  ./uszkodz_mp4.sh film1.mp4 film2.mp4 ...
#          ./uszkodz_mp4.sh *.mp4
# Opcje:   HEADER_LEN=64 ./uszkodz_mp4.sh film.mp4   (więcej zamazanych bajtów)

set -euo pipefail

MAGIC="MP4REV1!"       # znacznik na końcu uszkodzonego pliku
SIZE_LEN=20            # szerokość pola z rozmiarem (cyfry ASCII)
HEADER_LEN="${HEADER_LEN:-32}"   # ile bajtów nagłówka zamazać

usage() {
    echo "Użycie: $0 <plik.mp4> [plik2.mp4 ...]" >&2
    echo "Zamazuje pierwsze $HEADER_LEN bajtów nagłówka; oryginał chowa na końcu pliku." >&2
    exit 1
}

[ $# -ge 1 ] || usage

magic_len=${#MAGIC}
trailer_len=$((HEADER_LEN + SIZE_LEN + magic_len))

tmp=""
trap '[ -n "$tmp" ] && rm -f "$tmp"' EXIT

for f in "$@"; do
    if [ ! -f "$f" ]; then
        echo "POMINIĘTY (nie istnieje): $f" >&2
        continue
    fi

    size=$(( $(wc -c < "$f") ))          # rozmiar oryginalny

    # Idempotencyja: jeśli znacznik jest już na końcu — plik jest już uszkodzony
    if [ "$size" -ge "$magic_len" ] && [ "$(tail -c "$magic_len" "$f")" = "$MAGIC" ]; then
        echo "Już uszkodzony, pomijam: $f"
        continue
    fi

    # Plik musi zmieścić nagłówek + nasz trailer
    if [ "$size" -lt $((trailer_len + HEADER_LEN)) ]; then
        echo "POMINIĘTY (za mały): $f" >&2
        continue
    fi

    # 1) Zapisz oryginalne bajty nagłówka do pliku tymczasowego
    tmp=$(mktemp)
    dd if="$f" of="$tmp" bs=1 count="$HEADER_LEN" status=none
    if [ "$(wc -c < "$tmp")" -ne "$HEADER_LEN" ]; then
        echo "BŁĄD odczytu nagłówka: $f" >&2
        rm -f "$tmp"; tmp=""
        continue
    fi

    # 2) Dopisz trailer na końcu: [oryginalny nagłówek][rozmiar ASCII][znacznik]
    cat "$tmp" >> "$f"
    printf '%020d' "$size" >> "$f"
    printf '%s' "$MAGIC"   >> "$f"
    rm -f "$tmp"; tmp=""

    # 3) Zamazuj nagłówek zerami — plik staje się nieodtwarzalny
    dd if=/dev/zero of="$f" bs=1 count="$HEADER_LEN" conv=notrunc status=none

    new_size=$(( $(wc -c < "$f") ))
    echo "USZKODZONO: $f  (nagłówek $HEADER_LEN bajtów zamazany, rozmiar $size → $new_size)"
done

