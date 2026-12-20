# Gas comparison agent: step-by-step guide for Windows

(Mac users: see GUIDE_MAC.md. Mac and Windows teammates can work in the same team repository.)

This agent runs the whole study, shared by a team of up to 4 (or more) people:

1. **build-list** (one person, once): searches GitHub for Solidity repos created before the AI coding era. For each one it takes the **last commit before 30 Nov 2022** (ChatGPT's release), so the human code was written without AI help, and keeps the repos that already used Foundry and had tests at that commit. This master list is shared.
2. **run --n 10** (everyone, any time): claims the next 10 repos nobody has taken, and for each one:
   - builds it at the pinned commit and runs its tests,
   - picks up to 4 core contracts (the ones its tests use most),
   - has a neutral model (Llama on Groq, not one of the compared models) write a plain-English spec of each contract (no code),
   - has **ChatGPT, Gemini and Claude** rewrite each contract from that spec,
   - puts each version into the repo, runs the repo's own tests, and records gas (deployment and per test) plus pass/fail,
   - has each model optimize the human code and its own code, and measures again,
   - pushes the results to the shared repository.
3. **report** (anyone): combines everyone's results into tables and charts.

Every stage saves its work as it goes. If it stops (rate limit, crash, laptop closed), **run the same command again** and it carries on where it left off. Nothing is paid for twice: every LLM answer is cached in `cache/llm/`.

### What is free and what is not

| Part | Cost |
|---|---|
| GitHub API, Foundry, Python | Free |
| Gemini (Google AI Studio) | Free tier |
| Groq (writes the specs) | Free tier |
| **ChatGPT** | OpenAI's API has **no free tier**. Two options: the API with a small prepaid balance (about $1 to $3 for the whole study with `gpt-6-luna`), or **free copy-paste** through chatgpt.com. |
| **Claude** | Anthropic's API has **no free tier**. Two options: the API with a small prepaid balance (about $1 to $3 for the whole study with `claude-haiku-5-5`), or **free copy-paste** through claude.ai. |

**This setup uses the free copy-paste mode by default** (see "Free option: copy-paste mode" below), so the whole study costs nothing. The prices are estimates (about 360 requests per model for 120 contracts); you can set a spending limit in both consoles so it can never cost more than you allow.

---

## Step 1. Install the tools (one time, about 20 minutes)

### 1a. Git for Windows
Download from https://git-scm.com/download/win and install with the default options. This also gives you **Git Bash**.

Then open **PowerShell** and run this once, because some repos have very long file paths:
```powershell
git config --global core.longpaths true
```

### 1b. Python 3.12
Download from https://www.python.org/downloads/ (3.11 or newer works).
On the first install screen, **tick "Add python.exe to PATH"**, then click Install Now.

Check it in a **new** PowerShell window:
```powershell
python --version
```

### 1c. Foundry (forge)
Open **Git Bash** (Start menu, type "Git Bash") and run:
```bash
curl -L https://foundry.paradigm.xyz | bash
```
Close Git Bash, open it again, and run:
```bash
foundryup
```
Check it:
```bash
forge --version
```
If you prefer PowerShell, the Foundry book has a native PowerShell install too: https://getfoundry.sh/introduction/installation

> If `forge` works in Git Bash but not in PowerShell, either run the agent from Git Bash, or open `config.toml` and set
> `forge = "C:/Users/YOUR_NAME/.foundry/bin/forge.exe"`.

---

## Step 2. Set up the shared team repository

The 4 of you share one **private GitHub repository**. It holds the agent, the master list of repos, who is working on which repo, and everyone's results. Each person works on their own PC; the agent pulls and pushes to this repository automatically, so nobody works on the same repo twice and all results end up in one place. Nothing else (no website, no server) is needed.

### 2a. Akhila, once: create the repository

1. On github.com, click **New repository**. Name it e.g. `gas-study`, choose **Private**, and create it without a README.
2. Download `gas-agent.zip` from the project files and extract it to a short path, so that you get `C:\research\gas-study\agent.py`.
3. In PowerShell:
   ```powershell
   cd C:\research\gas-study
   git config --global user.name "Akhila"
   git config --global user.email "you@example.com"
   git init -b main
   git add .
   git commit -m "gas agent"
   git remote add origin https://github.com/YOUR-USERNAME/gas-study.git
   git push -u origin main
   ```
   The first push opens a browser window to sign in to GitHub.
4. On the repository page: **Settings > Collaborators > Add people**, and invite the other 3.

### 2b. Everyone (including Akhila): get your copy

Each teammate accepts the invite and clones the repository to a short path with **at least 20 GB free**:
```powershell
cd C:\research
git clone https://github.com/YOUR-USERNAME/gas-study.git
cd gas-study
git config --global user.name "Your Name"
git config --global user.email "you@example.com"
```
(Akhila already has the folder from 2a.) The name you set is shown in the team progress table (use the email of your GitHub account).

Then create a virtual environment and install the Python packages:
```powershell
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -r requirements.txt
```
If PowerShell says running scripts is disabled, run this once and try again:
`Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`

**Every time** you open a new PowerShell window later, run `cd C:\research\gas-study` and `.\.venv\Scripts\Activate.ps1` first.

---

## Step 3. Get your own free API keys (everyone, about 15 minutes)

Each person uses **their own** keys and free chat accounts, so the daily free limits add up across the team.

Copy the example key file:
```powershell
copy .env.example .env
notepad .env
```
Paste each key after the `=` sign and save. **Never share or upload `.env`.**

| Key | Where to get it | Notes |
|---|---|---|
| `GITHUB_TOKEN` | https://github.com/settings/personal-access-tokens/new | Free. Only needed by the one person who runs `build-list` (Step 4). Fine-grained token with "Public repositories (read-only)". |
| `GEMINI_API_KEY` | https://aistudio.google.com/apikey | Free tier. |
| `GROQ_API_KEY` | https://console.groq.com/keys | Free tier. Used for the specs. |
| `OPENAI_API_KEY` | https://platform.openai.com/api-keys | Optional: only if you switch ChatGPT to the paid API. |
| `ANTHROPIC_API_KEY` | https://platform.claude.com (API keys page) | Optional: only if you switch Claude to the paid API. |

Check everything:
```powershell
python agent.py check
python agent.py ping
```
`check` shows which tools and keys were found. `ping` sends one tiny message to each API model (Gemini and Groq; the copy-paste models are skipped).
If a model answers **"model not found"**, open `config.toml`, find that `[providers.xxx]` block and change `model = ...` to a model listed on the provider's website. Model names change every few months.

### Which model versions are used

| Name in results | Default model | Why |
|---|---|---|
| `chatgpt_web` (default) | whatever chatgpt.com's free plan uses that day | Free. Write down the model name shown in the chat. |
| `gemini` | `gemini-2.5-flash` | Best model on Gemini's free tier |
| `claude_web` (default) | whatever claude.ai's free plan uses that day | Free. Write down the model name shown in the chat. |
| `chatgpt` (paid option) | `gpt-6-luna` (OpenAI API) | OpenAI's cheapest current model |
| `claude` (paid option) | `claude-haiku-5-5` (Anthropic API) | Anthropic's cheapest current model, same price as gpt-6-luna |

To compare bigger models, change `model` to `gpt-6.2-sol` and `claude-sonnet-5-5` (both $2 / $10 per million tokens, roughly $20 to $35 each for the study). Report the exact model names in your paper; `results.csv` has them in the `source_model` and `optimizer_model` columns.

Claude's current models don't accept a custom temperature, so the agent sends none to Claude (and to OpenAI models that reject it). Gemini gets `temperature = 0.2`. Mention this in your methods section.

### Free option: copy-paste mode

ChatGPT and Claude are used through their free chat websites. This is already set in `config.toml`:
   ```toml
   generators  = ["chatgpt_web", "gemini", "claude_web"]
   optimizers  = ["chatgpt_web", "gemini", "claude_web"]
   ```

1. Make free accounts at chatgpt.com and claude.ai.
2. Run `python agent.py run --n 10` as usual. For these two models the agent saves each prompt instead of sending it, and prints `prompts are waiting`.
3. Run the helper and follow it:
   ```powershell
   python agent.py paste chatgpt_web
   ```
   It first asks which model the website says it is using (this is saved with every answer for your paper). Then it puts a prompt on your clipboard. Open a **new chat** at chatgpt.com, press Ctrl+V, wait for the full answer, click the answer's Copy button, and press Enter in PowerShell. Repeat. Do the same with `python agent.py paste claude_web` at claude.ai.
4. Run `python agent.py run` again; it picks up the pasted answers.

Be aware: this is about 360 pastes per model (roughly 4 to 6 hours each, spread over several days because the free chat plans have daily message limits). The free websites also choose the model version themselves and can't be set to a temperature, so note the date and the model shown in the chat for your paper. Always start a new chat for each prompt so earlier answers don't influence the next one.

A free middle ground for ChatGPT: `gptoss` in `config.toml` is OpenAI's open-weight model gpt-oss-120b on Groq's free tier. It is made by OpenAI but it is not ChatGPT, so only use it if your supervisor accepts that.

---

## Step 4. Build the master list of repos (ONE person, once, about 1 to 2 hours)

Only one person (say Akhila) does this:
```powershell
python agent.py build-list
```
It searches GitHub for Solidity repos created between June 2021 and the cutoff. For each one it finds the last commit before 30 Nov 2022 and checks that the repo already had `foundry.toml` and a `test/` folder at that commit (2 API calls per repo, GitHub allows about 2,500 repos an hour). The list, with each pinned commit and its date, is saved to `data/queue/repos.csv` and pushed to the team repository. If it stops, run it again; it continues where it left off.

The list is in a fixed random order (seed in `config.toml`), so working through it from the top gives a random sample.

Building and testing each repo happens later, while you work through the list (Step 6). Repos that don't build or have no usable contract are marked `skipped` with the reason.

Foundry only came out in December 2021, so expect roughly 300 to 500 usable programs (up to 4 contracts per repo). To find more later, lower `min_stars` or move `created_from` earlier in `config.toml` and run `build-list` again. Hardhat/Truffle repos are the next step after that.

---

## Step 5. Dry run (recommended, 5 minutes, uses no API quota)

Everyone should do this once after `git pull` has brought in the master list. It checks the full pipeline on the first 3 buildable repos with a fake model that returns the human code unchanged:
```powershell
git pull
python agent.py dryrun
```
It writes into `data_dryrun/` and `reports_dryrun/` (not shared). Every gas difference in the printed table should be **0.0**. If yes, the measuring works on your machine.

---

## Step 6. Work through the list (everyone, whenever you have time)

```powershell
python agent.py run --n 10
```
This:
1. pulls the latest state from the team repository,
2. **claims the next 10 free repos** under your name (if two people claim at the same moment, git refuses one and the agent simply takes the next ones),
3. for each repo: builds and tests it, picks up to 4 contracts, writes the specs (Groq), generates (Gemini automatically, ChatGPT/Claude as copy-paste prompts), measures gas, optimizes, measures again,
4. pushes your results and the repo's status after every repo.

Pick any `--n` you like. For the copy-paste models, the repos wait until you paste the answers:
```powershell
python agent.py paste chatgpt_web     # at chatgpt.com
python agent.py paste claude_web      # at claude.ai
python agent.py run                   # continues your unfinished repos
```
`run` always finishes your own unfinished repos before it claims new ones. A repo needs two rounds of pasting: first the "generate" prompts, then, after `run` has measured them, the "optimize" prompts. A repo is marked `done` when every step is finished.

See the whole team's progress:
```powershell
python agent.py team
```
Example:
```
repos in the list: 1450
  done: 37   skipped (don't build or no usable contract): 52   in progress: 18   not started: 1343
contracts picked so far: 96
  Akhila           done: 12  claimed: 5  skipped: 14
  ...
```

Good to know:
- **Can't continue for a while?** Run `python agent.py release` to give your unfinished repos back to the team.
- **Forgot?** A claim with no progress for 3 days (`stale_hours` in `config.toml`) is automatically taken over by the next person who runs `run`. Everything you already pushed is kept and reused.
- **A free quota ran out** (e.g. Gemini's daily limit): the agent prints `STOP gemini for this run`, keeps going with the rest, and those repos stay `claimed` until a later `run`.
- **Don't edit files under `data/` by hand**; the agent commits them. Settings in `config.toml` are shared: change them only together, before you start, so everyone runs the same study.

---

## Step 7. Read the results

Anyone can make the combined tables and charts from everyone's pushed results:
```powershell
python agent.py report
```
They go into `reports/` (on your PC only, made fresh each time):

| File | What is in it |
|---|---|
| `reports/repos.csv` | Every processed repo: pinned commit and date, build/test result, who worked on it, status. |
| `reports/contracts.csv` | Every picked contract with its test count. |
| `reports/results.csv` | One row per contract version: which model wrote it, which model optimized it, compiled yes/no, tests passed, deployment gas, execution gas, and % change vs the human code and vs the version before optimization. |
| `reports/summary.csv` | One row per group (human, each model, human optimized by each model, each model's code optimized by itself) with compile rate, pass rate and median gas change. |
| `reports/charts/1_correctness_by_model.png` | How often each model's rewrite compiles and passes all tests. |
| `reports/charts/2_ai_vs_human_gas.png` | Gas of correct AI rewrites vs the human original, per model. |
| `reports/charts/3_optimization_effect.png` | What AI optimization saves on human code vs on AI code. |
| `data/contracts/<id>/` | Shared. Everything for one contract: the original, the interface, the spec, every generated and optimized version, and the raw measurements. |
| `cache/llm/` | On each person's PC: every prompt and answer with timestamps (and, for copy-paste, the model name the website showed). |

How the numbers are measured:

- **Correct** means the version compiles and passes every test that the human version passes (the repo's own tests that use the contract).
- **Deployment gas** comes from `forge test --gas-report`.
- **Execution gas** is the gas of each test, summed over the tests that pass in **both** versions, so a broken function never looks "cheaper".
- Gas comparisons in the summary and charts only use **correct** versions.
- Fuzz tests use a fixed seed (`fuzz_seed` in `config.toml`), so runs are repeatable.
- AI code is only optimized if it passed the tests first (use `--include-incorrect` to change that).

All prompts are in `gasagent/prompts.py`. Keep them fixed during the study and quote them in your paper.

---

## Time and cost (about 400 programs, shared by 4 people)

Each program needs about 3 requests per compared model (generate, optimize the human code, optimize the model's own code; the last only when its version passed the tests), plus 1 spec.

| Model | How | Total for ~400 programs | Per person (4 people) |
|---|---|---|---|
| Groq (specs) | automatic, free | ~400 requests | ~100, under a day |
| Gemini | automatic, free (~240/day per key) | ~1,200 requests | ~300, about 2 days |
| ChatGPT | copy-paste at chatgpt.com | ~1,200 pastes | ~300 pastes |
| Claude | copy-paste at claude.ai | ~1,200 pastes | ~300 pastes |

At about a minute per paste (most of it waiting for the answer), that is roughly **10 hours of pasting per person**, spread over a few weeks because the free chat plans limit how many messages you can send per day. Everything else runs by itself. Cost: **$0**.

---

## Settings you may want to change (`config.toml`)

| Setting | Default | Meaning |
|---|---|---|
| `stale_hours` | 72 | After this long without progress, anyone can take over a claim. |
| `min_passing_tests` | 3 | Minimum passing tests for a repo to count. |
| `per_repo` | 4 | Up to this many tested contracts per repo. |
| `min_lines` / `max_lines` | 40 / 600 | Contract size range. |
| `ai_cutoff` | `"2022-11-30"` | Only code committed before this date is used. `"2022-06-21"` (Copilot general availability) is stricter but leaves fewer repos. |
| `min_stars` | 3 | Lower it to find more pre-cutoff repos. |
| `generators` / `optimizers` | chatgpt, gemini, claude | Which models to compare. |
| `optimize_ai` | `"self"` | `"all"` lets every model optimize every model's code (3 times more calls). |
| `temperature` | 0.2 | Same for every model. |
| `run_npm_install` | false | Set to true (and install Node.js) to also use repos that need npm packages. |

To add another model (for example a local model through Ollama), add its key to `.env` and its name to `generators`; any OpenAI-compatible API works with a new `[providers.name]` block.

---

## Troubleshooting

| Problem | Fix |
|---|---|
| `'forge' not found` | Set the full path in `config.toml`: `forge = "C:/Users/YOU/.foundry/bin/forge.exe"` |
| `Filename too long` during clone | Run `git config --global core.longpaths true` and use a short folder like `C:\research` |
| Many repos rejected with `needs npm packages` | Install Node.js LTS and set `run_npm_install = true` |
| `HTTP 401` / `403` from a model | The key in `.env` is wrong or expired |
| Claude or ChatGPT says out of credit / quota | Add balance in the provider's console; finished work is kept |
| `paste` doesn't copy anything | Make sure Python was installed with "tcl/tk" (default on Windows). Otherwise the helper shows the prompt file path; open it, paste it, and save the answer in a file with the same name ending `.answer.md`. |
| `model not found` | Change `model` for that provider in `config.toml` |
| A stage seems stuck | It may be waiting out a rate limit (it prints the wait). Ctrl+C is always safe. |
| Want to start a stage over | Delete its output: e.g. `data/contracts/*/gen/groq.sol` to regenerate Groq's versions, or `data/contracts/*/measure/` to re-measure (or use `measure --force`). |
| Disk full | Delete the `work/` folder. Repos are re-cloned at the pinned commit when needed. |
| `git pull failed` / `git push kept failing` | Run `git status`. If you changed files by hand, undo that (`git checkout -- <file>`), then run again. Make sure you can push: `git push` should work without errors. |
| Someone has to stop for good | They run `python agent.py release`; their finished work stays. |
