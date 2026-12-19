"""Build a self-contained page with the actual MoonBit library."""
from base64 import b64encode
from pathlib import Path
import subprocess


HERE = Path(__file__).resolve().parent
ENGINE = "_build/js/release/build/local/tickjoin_lab/tickjoin_lab.js"


def read(path):
    return (HERE / path).read_text(encoding="utf8")


def bundle():
    subprocess.run(
        ["moon", "build", ".", "--target", "js", "--release"],
        cwd=HERE, check=True,
    )
    html = read("index.html")
    css = read("style.css")
    script = read("ui.mjs")
    for src in [ENGINE, "chart.mjs", "records.mjs"]:
        token = f'"./{src}"'
        if script.count(token) != 1:
            raise ValueError(f"missing import: {src}")
        encoded = b64encode((HERE / src).read_bytes()).decode("ascii")
        script = script.replace(token, f'"data:text/javascript;base64,{encoded}"')
    if "</script" in script.lower() or "</style" in css.lower():
        raise ValueError("unexpected closing tag")
    html = html.replace('<link rel="stylesheet" href="style.css">', f"<style>{css}</style>")
    html = html.replace('<script type="module" src="ui.mjs"></script>',
                        f'<script type="module">{script}</script>')
    if html.count("data:text/javascript;base64,") != 3 or "<style>" not in html:
        raise ValueError("incomplete bundle")
    dest = HERE / "_build" / "TickJoin.html"
    dest.write_bytes(html.encode("utf8"))
    print(dest)


if __name__ == "__main__":
    bundle()
