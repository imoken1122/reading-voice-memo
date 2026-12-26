"""Generate Japanese evaluation fixtures and benchmark local ASR."""
import argparse
import csv
import json
import re
import statistics
import subprocess
import time
import unicodedata
import wave
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
AUDIO = ROOT / "runs" / "fixtures"


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True)


def check_wav(path):
    with wave.open(str(path)) as wav:
        actual = wav.getnchannels(), wav.getsampwidth(), wav.getframerate()
        if actual != (1, 2, 16000):
            raise ValueError(f"{path}: expected 16 kHz mono 16-bit PCM, got {actual}")
        return wav.getnframes() / wav.getframerate()


def synthesize(row, duration=None):
    name = row["id"] if duration is None else row["id"] + "-30s"
    wav = AUDIO / (name + ".wav")
    aiff = wav.with_suffix(".aiff")
    rate = 170
    for _ in range(5):
        run("say", "-v", "Kyoko", "-r", str(rate), "-o", str(aiff), row["text"])
        natural_duration = float(run(
            "ffprobe", "-v", "error", "-show_entries", "format=duration",
            "-of", "csv=p=0", str(aiff),
        ).stdout)
        lower, upper = (24, 36) if duration else (10, 30)
        if lower <= natural_duration <= upper:
            break
        target = 30 if duration else (12 if natural_duration < 10 else 27)
        next_rate = round(rate * natural_duration / target)
        if not 80 <= next_rate <= 350 or next_rate == rate:
            raise ValueError(f"{name}: could not generate 10–30 s of speech")
        rate = next_rate
    else:
        raise ValueError(f"{name}: speech duration stayed outside 10–30 s")
    filters = ("-af", f"atempo={natural_duration / 30:.9f},apad=whole_dur=30", "-t", "30") if duration else ()
    run("ffmpeg", "-y", "-loglevel", "error", "-i", str(aiff),
        *filters, "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", str(wav))
    return wav, rate


def normalize(text):
    text = unicodedata.normalize("NFKC", text)
    return re.sub(r"[\W_]+", "", text)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "build/whisper/bin/whisper-cli")
    parser.add_argument("--model", type=Path, default=ROOT / "models/ggml-small.bin")
    parser.add_argument("--cpu", action="store_true")
    parser.add_argument("--prepare", action="store_true", help="Generate and validate all audio without inference")
    parser.add_argument("--smoke", action="store_true", help="Transcribe only the first fixture")
    args = parser.parse_args()
    with (ROOT / "fixtures/ja.tsv").open(encoding="utf-8") as handle:
        rows = list(csv.DictReader(handle, delimiter="\t"))
    cases = [(row, None) for row in (rows[:1] if args.smoke else rows)]
    if not args.smoke:
        cases.extend(
            (dict(row, text=row["text"] + rows[index + 1]["text"]), 30)
            for index, row in enumerate(rows) if index % 4 == 0
        )
    AUDIO.mkdir(parents=True, exist_ok=True)
    manifest = AUDIO / "manifest.json"
    if args.prepare or not manifest.exists():
        prepared = []
        for row, target in cases:
            wav, rate = synthesize(row, target)
            duration = check_wav(wav)
            if not 10 <= duration <= 30 or (target and duration != target):
                raise ValueError(f"{wav}: unexpected duration {duration}")
            prepared.append(dict(row, wav=wav.name, duration=duration, rate=rate))
        if args.smoke:
            print(prepared)
        else:
            manifest.write_text(json.dumps(prepared, ensure_ascii=False, indent=2))
    else:
        prepared = json.loads(manifest.read_text())[:1] if args.smoke else json.loads(manifest.read_text())
    if args.prepare:
        print(f"Validated {len(prepared)} WAV inputs")
        return
    label = ("cpu" if args.cpu else "metal") + ("-smoke" if args.smoke else "")
    if args.model.resolve() != ROOT / "models/ggml-small.bin":
        label += "-" + args.model.stem
    results_dir = ROOT / "runs" / label
    results_dir.mkdir(parents=True, exist_ok=True)
    results = []
    for case in prepared:
        wav = AUDIO / case["wav"]
        duration = check_wav(wav)
        prefix = results_dir / wav.stem
        command = [str(args.cli.resolve()), "-m", str(args.model.resolve()),
                   "-f", str(wav), "-l", "ja", "-t", "4", "-otxt", "-of", str(prefix)]
        if args.cpu:
            command.append("-ng")
        start = time.monotonic()
        process = subprocess.run(command, capture_output=True, text=True)
        elapsed = time.monotonic() - start
        prefix.with_suffix(".log").write_text(process.stderr)
        process.check_returncode()
        transcript = prefix.with_suffix(".txt").read_text().strip()
        terms = case["terms"].split("|")
        hits = [term for term in terms if normalize(term) in normalize(transcript)]
        results.append(dict(case, duration=duration, seconds=elapsed, hits=hits, transcript=transcript))
        print(f"{wav.stem}: {duration:.2f} s audio, {elapsed:.2f} s wall, {len(hits)}/{len(terms)} hits", flush=True)
    primary = [result for result in results if not result["wav"].endswith("-30s.wav")]
    timed = [result["seconds"] for result in results if result["wav"].endswith("-30s.wav")]
    summary = {
        "samples": len(primary),
        "keyword_hits": sum(len(r["hits"]) for r in primary),
        "keyword_total": sum(len(r["terms"].split("|")) for r in primary),
        "page_hits": sum(r["terms"].split("|")[0] in r["hits"] for r in primary),
        "median_30s_wall_seconds": statistics.median(timed) if timed else None,
    }
    summary["non_page_keyword_hits"] = summary["keyword_hits"] - summary["page_hits"]
    summary["non_page_keyword_total"] = summary["keyword_total"] - len(primary)
    (results_dir / "report.json").write_text(
        json.dumps(dict(summary=summary, results=results), ensure_ascii=False, indent=2)
    )
    print(json.dumps(summary))


if __name__ == "__main__":
    main()
