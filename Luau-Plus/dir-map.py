from pathlib import Path

SEPARATOR = "-" * 71  # -----------------------------------------------------------------------


def scan_directory(
    target_dir: str,
    max_depth: int = 5,
    output_file: str = "directory_map.txt",
) -> None:
    root = Path(target_dir).resolve()
    out_path = Path(output_file).resolve()
    self_script = Path(__file__).resolve()

    if not root.exists() or not root.is_dir():
        raise ValueError(f"Invalid directory path: {target_dir}")

    tree_lines: list[str] = [f"{root.name}/ ({root})"]
    file_blocks: list[str] = []

    def read_file_content(file_path: Path) -> str:
        try:
            return file_path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            raw_bytes = file_path.read_bytes()
            if b"\x00" in raw_bytes[:1024]:
                return f"[Binary file skipped - {len(raw_bytes)} bytes]"
            return raw_bytes.decode("utf-8", errors="replace")
        except OSError as exc:
            return f"[Error reading file: {exc}]"

    def is_ignored_file(path: Path) -> bool:
        if not path.is_file():
            return False
        resolved = path.resolve()
        return resolved == out_path or resolved == self_script

    def walk(current_path: Path, depth: int, prefix: str) -> None:
        entries = sorted(
            current_path.iterdir(),
            key=lambda p: (not p.is_dir(), p.name.lower()),
        )

        filtered_entries = [p for p in entries if not is_ignored_file(p)]

        if depth >= max_depth:
            visible_entries = [p for p in filtered_entries if p.is_file()]
        else:
            visible_entries = filtered_entries

        total = len(visible_entries)
        for index, entry in enumerate(visible_entries):
            is_last = index == total - 1
            connector = "└── " if is_last else "├── "
            next_prefix = prefix + ("    " if is_last else "│   ")

            if entry.is_dir():
                tree_lines.append(f"{prefix}{connector}{entry.name}/")
                if depth < max_depth:
                    walk(entry, depth + 1, next_prefix)
            elif entry.is_file():
                tree_lines.append(f"{prefix}{connector}{entry.name}")
                content = read_file_content(entry)
                block = (
                    f"{SEPARATOR}\n"
                    f"FileName: {entry.name}\n"
                    f"File Source:\n"
                    f"{content}"
                )
                file_blocks.append(block)

    walk(root, depth=0, prefix="")

    footer = f"\n{SEPARATOR}" if file_blocks else ""
    report_parts = [
        f"=== DIRECTORY MAP (MAX SUBFOLDER DEPTH: {max_depth}) ===",
        "\n".join(tree_lines),
        f"\n=== FILE SOURCES ===\n{SEPARATOR}",
        "\n".join(file_blocks) if file_blocks else "No files found.",
        footer,
    ]

    out_path.write_text("\n".join(report_parts), encoding="utf-8")
    print(f"Scan complete. Saved output to: {out_path}")


if __name__ == "__main__":
    folder_to_scan = input("Enter the directory path to scan: ").strip().strip('"')
    scan_directory(folder_to_scan, max_depth=5, output_file="directory_map.txt")