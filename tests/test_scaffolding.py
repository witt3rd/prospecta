"""Scaffolding acceptance tests for prospecta.

These tests verify the bootstrap layout: package, modules, packaging metadata.
"""


def test_pyproject_toml_parses():
    import tomllib
    from pathlib import Path
    data = tomllib.loads(Path("pyproject.toml").read_text())
    assert data["project"]["name"] == "prospecta"
    assert data["project"]["version"] == Path("VERSION").read_text().strip()


def test_docker_compose_parses():
    import yaml
    from pathlib import Path
    data = yaml.safe_load(Path("docker-compose.yml").read_text())
    assert "postgres" in data["services"]
    assert "pgvector/pgvector" in data["services"]["postgres"]["image"]

def test_gitignore_contents():
    from pathlib import Path
    text = Path(".gitignore").read_text()
    for pattern in [".env", "__pycache__", "*.egg-info", ".pytest_cache"]:
        assert pattern in text


def test_readme_describes_the_architecture():
    """The front door names the design that runs: the write path, the stages and the contract."""
    from pathlib import Path
    text = Path("README.md").read_text()
    for phrase in ["hybrid_chunk", "cross-encoder", "cited", "expand_and_recall",
                   "docs/postgres-hybrid.md"]:
        assert phrase in text, f"README.md no longer mentions {phrase!r}"


def test_package_metadata_matches_the_readme():
    import tomllib
    from pathlib import Path
    project = tomllib.loads(Path("pyproject.toml").read_text())["project"]
    assert project["readme"] == "README.md" and Path(project["readme"]).is_file()
    assert "bilateral" not in project["description"].lower()


def test_env_example_has_database_url():
    from pathlib import Path
    text = Path(".env.example").read_text()
    assert "DATABASE_URL" in text
