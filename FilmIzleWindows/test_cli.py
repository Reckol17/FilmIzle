"""
Hizli CLI testi: pencere acmadan dogrudan film linkini cozup oynaticida baslatir.
Kullanim:
    python test_cli.py https://hdfilmkedisi.com/film/suikast-treni
    python test_cli.py https://hdfilmkedisi.com/film/davet --no-play
"""

import argparse
import sys

from extractor import ExtractionError, LocalHLSServer, extract_movie, find_player, launch_player


def main() -> int:
    parser = argparse.ArgumentParser(description="hdfilmkedisi.com HLS extractor CLI test")
    parser.add_argument("url", help="Film sayfasi linki (orn: https://hdfilmkedisi.com/film/suikast-treni)")
    parser.add_argument("--max-height", type=int, default=1600, help="Maksimum cozunurluk yuksekligi (0 = sinirsiz)")
    parser.add_argument("--audio", choices=("tr", "en"), default="tr", help="Varsayilan ses dili")
    parser.add_argument("--no-play", action="store_true", help="Sadece akisi coz, oynaticiyi acma")
    args = parser.parse_args()

    server = LocalHLSServer()
    try:
        res = extract_movie(
            args.url,
            max_height=args.max_height,
            max_width=2560,
            lock_single_variant=True,
            output_root=server.root_dir,
            server=server,
        )
        print(f"Baslik    : {res['title']} (id={res['movie_id']})")
        print(f"Kaynak    : {res['source_label']} ({'fMP4' if res['uses_fmp4'] else 'MPEG-TS'})")
        print(f"Kalite    : {', '.join(res['qualities'])} (sabit)")
        print(f"Sesler    : {', '.join(a['name'] for a in res['audio_tracks'])}")
        print(f"Altyazilar: {', '.join(s['label'] for s in res['subtitles']) or 'Yok'}")
        print(f"Klasor    : {res['bundle_dir']}")

        if args.no_play:
            return 0

        ptype, ppath = find_player()
        print(f"Oynatici  : {ptype or 'YOK'} ({ppath or '-'})")
        _, proc = launch_player(res, server, preferred_audio=args.audio)
        print("Oynatici baslatildi. Kapatana kadar bu pencereyi acik tut...")
        proc.wait()
        return 0
    except ExtractionError as exc:
        print(f"HATA: {exc}", file=sys.stderr)
        return 1
    finally:
        server.shutdown()


if __name__ == "__main__":
    raise SystemExit(main())
