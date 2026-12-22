# Gas comparison agent

Compares the gas use of human-written Solidity with versions regenerated and optimized by
ChatGPT, GPT-OSS (on Groq), Gemini and Claude (Sonnet 5.6 and Haiku 5.5). Human code comes from GitHub repos pinned to their last commit before
30 Nov 2022 (pre-AI), measured with each repo's own Foundry tests. A team shares the work through
this git repository: everyone claims the next repos from a shared list and pushes results.

**Start here:** [GUIDE.md](GUIDE.md) for Windows, [GUIDE_MAC.md](GUIDE_MAC.md) for Mac.

```
python agent.py check             # tools and keys
python agent.py dryrun            # test the pipeline with no API use
python agent.py run --n 10        # work on 10 repos (your unfinished ones first, then new ones), push results
python agent.py paste             # optional: paste answers Gemini did not give
python agent.py team              # team progress
python agent.py report            # one Excel file (reports/study-report.xlsx) + CSV tables and charts
python agent.py release           # give your unfinished repos back
```

**Foundry 0.3.0 is required** (the agent checks). Node.js is optional (15 repos need it). The 135 repos and 235 contracts in `list/` were each built and tested.

Layout:
- `list/` the verified repos and contracts the agent works through
- `agent.py` command line, `config.toml` all settings (shared by the team)
- `gasagent/` code: `collect.py`, `filter_repos.py`, `pick.py`, `llm.py`, `apps.py`, `paste.py`, `prompts.py`,
  `generate.py`, `measure.py`, `queue.py`, `report.py`, `workbook.py`, `solidity.py`
- `data/` shared: claims, per-repo and per-contract results (committed by the agent)
- `work/` cloned repos, `cache/` LLM answers, `reports/` combined tables: local only
