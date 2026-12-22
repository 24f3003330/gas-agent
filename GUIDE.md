# Gas comparison agent: step-by-step guide for Windows

(Mac users: see GUIDE_MAC.md. Mac and Windows teammates can work in the same team repository.)

This agent runs the whole study, shared by a team of up to 4 (or more) people:

1. **The list comes with the agent.** `list/repos.csv` has 135 repos and `list/contracts.csv` has 235 contracts. Each repo was created before ChatGPT's release and is pinned to its **last commit before 30 Nov 2022**. Every one was built and passed all its own tests on Foundry 0.3.0, and those tests fail when the listed contracts are broken on purpose. Every contract uses Solidity 0.8, states an MIT, Apache or GPL-family licence, has at most 10% assembly and imports at most 3 external libraries.
2. **run --n 10** (everyone, any time): claims the next 10 repos nobody has taken, and for each one:
   - builds it at the pinned commit and runs its tests,
   - takes the contracts named in the list (up to 4 per repo),
   - has a separate model (gpt-oss-120b on Groq, not one of the five compared models) write a plain-English spec of each contract (no code),
   - has **ChatGPT, Grok, Gemini and two Claude models (Sonnet 5.6 and Haiku 5.5)** rewrite each contract from that spec,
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

**This setup uses the free copy-paste mode by default** (see "Free option: copy-paste mode" below), so the whole study costs nothing. The prices are estimates (about 700 requests per model for 235 contracts); you can set a spending limit in both consoles so it can never cost more than you allow.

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

### 1c. Foundry 0.3.0 (forge)

**Everyone must use version 0.3.0.** Newer versions (1.x) dropped a kind of test that many 2022 repos use, so their tests fail. The agent refuses to run with any other version.

1. Download https://github.com/foundry-rs/foundry/releases/download/v0.3.0/foundry_v0.3.0_win32_amd64.zip
2. Extract it into `C:\foundry\bin`, so that you get `C:\foundry\bin\forge.exe`.
3. In PowerShell, add that folder to the front of your PATH:
   ```powershell
   [Environment]::SetEnvironmentVariable("Path", "C:\foundry\bin;" + [Environment]::GetEnvironmentVariable("Path", "User"), "User")
   ```
4. Close PowerShell, open a new window, and check that this shows `0.3.0`:
   ```powershell
   forge --version
   ```

> If it still shows 1.x, run `where.exe forge` to see which copies you have. Either delete the other one, or open `config.toml` and set
> `forge = "C:/foundry/bin/forge.exe"`. `config.toml` is shared, so only do that if everyone uses the same folder.

### 1d. Node.js (optional)

15 of the 135 repos also need packages from npm. If you want the agent to give you those repos too, install the **LTS** version of Node.js from https://nodejs.org with the default options, open a new window, and check that `npm --version` prints a number. Without Node.js the agent simply leaves those repos for teammates who have it. At least one person in the team should install it.

---

## Step 2. Set up the shared team repository

The 4 of you share one **private GitHub repository**. It holds the agent, the list of repos, who is working on which repo, and everyone's results. Each person works on their own PC; the agent pulls and pushes to this repository automatically, so nobody works on the same repo twice and all results end up in one place. Nothing else (no website, no server) is needed.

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

### 2c. Already have a team repository from an earlier version? Update it like this

Your results, claims, keys and settings are kept.

1. Everyone: if you have pasted answers, run `python agent.py run` once first, so they are saved.
2. Everyone: install Foundry 0.3.0 (step 1c).
3. **One person**: download `gas-agent-update.zip` from the project files, then run the lines below. They replace the agent's code and guides. The zip has no `config.toml`, `.env` or `data/`, so those stay as they are.
   ```powershell
   cd C:\research\gas-study
   git pull
   Expand-Archive -Force "$HOME\Downloads\gas-agent-update.zip" .
   git add .gitattributes agent.py gasagent list requirements.txt README.md GUIDE.md GUIDE_MAC.md
   git commit -m "agent uses the verified list"
   git push
   ```
4. Everyone else: `git pull`.
5. Everyone: run `.\.venv\Scripts\Activate.ps1` and then `pip install -r requirements.txt` once. The Excel report needs one new package (openpyxl).

What happens to earlier work:
- Repos that were skipped before but are on the list become free again.
- Your finished repos that are on the list are checked again on your next `run`, and measured again if they were not measured with Foundry 0.3.0. The AI code you already collected is reused, so you don't paste it again. Listed contracts that were not covered before are added.
- Repos that are not on the list are no longer handed out. Their results stay in `results.csv` with `on_list = no`, and are left out of the summary and charts.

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
| `GITHUB_TOKEN` | https://github.com/settings/personal-access-tokens/new | Not needed, leave it empty. Only used if you switch the list off and search GitHub yourself. Git never signs in with it. |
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
If a model answers **"model not found"**, run `python agent.py models gemini` (or `groq`) to list the model names your key can use, then change `model = ...` in that `[providers.xxx]` block of `config.toml`. Model names change every few months. Decide on a change together, because everyone should use the same models.

### Which model versions are used

| Name in results | Default model | Why |
|---|---|---|
| `chatgpt_web` (default) | whatever chatgpt.com's free plan uses that day | Free. Write down the model name shown in the chat. |
| `gemini` | `gemini-3.5-flash-lite` | The model Google offers new free-tier users (try `gemini-3.5-flash` if your key has it) |
| `grok_web` (default) | whatever grok.com's free plan uses that day | Free. Write down the model name shown in the chat. |
| `claude_web` (default) | Sonnet 5.6 on claude.ai | Free. Choose it in the model menu. |
| `claude_haiku_web` (default) | Haiku 5.5 on claude.ai | Free. Choose it in the model menu. |
| `chatgpt` (paid option) | `gpt-6-luna` (OpenAI API) | OpenAI's cheapest current model |
| `claude` (paid option) | `claude-haiku-5-5` (Anthropic API) | Anthropic's cheapest current model, same price as gpt-6-luna |

To compare bigger models, change `model` to `gpt-6.2-sol` and `claude-sonnet-5-5` (both $2 / $10 per million tokens, roughly $20 to $35 each for the study). Report the exact model names in your paper; `results.csv` has them in the `source_model` and `optimizer_model` columns.

Claude's current models don't accept a custom temperature, so the agent sends none to Claude (and to OpenAI models that reject it). Gemini gets `temperature = 0.2`. Mention this in your methods section.

### Free option: copy-paste mode

ChatGPT, Grok and both Claude models are used through their free chat websites. This is already set in `config.toml`:
   ```toml
   generators  = ["chatgpt_web", "grok_web", "claude_web", "claude_haiku_web", "gemini"]
   optimizers  = ["chatgpt_web", "grok_web", "claude_web", "claude_haiku_web", "gemini"]
   ```

1. Make free accounts at chatgpt.com, grok.com and claude.ai.
2. Run `python agent.py run --n 10` as usual. For these four models the agent saves each prompt instead of sending it.
3. When the run has done everything it can by itself, it asks for these answers in the same window. It first asks which model each website is using (this is saved with every answer for your paper). For Claude, open **two tabs** of claude.ai and choose Sonnet 5.6 in one and Haiku 5.5 in the other. Then it puts a prompt on your clipboard. Paste it into a **new chat** in every tab, then copy the answers back one by one. Step 6 has the details.
4. Check the model menu again in every new chat. Both Claude models share one free message limit, so claude.ai will probably be the first website to stop you. Type `s` for that model and go on with the others.

Be aware: this is about 700 pastes per model for the whole team (about 2,800 for the four websites, 700 per person, spread over many days because the free chat plans have daily message limits). The free websites also choose the model version themselves and can't be set to a temperature, so note the date and the model shown in the chat for your paper. Always start a new chat for each prompt so earlier answers don't influence the next one.

A free middle ground for ChatGPT: `gptoss` in `config.toml` is OpenAI's open-weight model gpt-oss-120b on Groq's free tier. It is made by OpenAI but it is not ChatGPT, so only use it if your supervisor accepts that.

---

## Step 4. The list of repos (nothing to do)

The list ships with the agent in the `list/` folder, so nobody needs to run `build-list` any more. It is in a fixed random order, so working through it from the top gives a random sample.

Some listed contracts are **libraries** or **abstract contracts**, which cannot be deployed on their own. They have no deployment gas of their own, so that column is empty for them; their execution gas is measured like any other. A few normal contracts also have an empty deployment gas, because Foundry does not report it for them.

To go beyond this list later (for example with Hardhat or Truffle repos), set `use_verified_list = false` under `[list]` in `config.toml` and run `python agent.py build-list`.

---

## Step 5. Dry run (recommended, 5 minutes, uses no API quota)

Everyone should do this once. It checks the full pipeline on the first 3 buildable repos with a fake model that returns the human code unchanged:
```powershell
git pull
python agent.py dryrun
```
It writes into `data_dryrun/` and `reports_dryrun/` (not shared). The Excel report in there is marked TEST RUN on every sheet, so it can't be mistaken for real results. Every gas difference in the printed table should be **0.0** (or within 0.1). If yes, the measuring works on your machine.

---

## Step 6. Work through the list (everyone, whenever you have time)

```powershell
python agent.py run --n 10
```
This:
1. pulls the latest state from the team repository,
2. **claims the next 10 free repos** under your name (if two people claim at the same moment, git refuses one and the agent simply takes the next ones). A small file, `data/queue/next.txt`, points to the next repo nobody has claimed, so the agent starts looking there. Repos that were given back or abandoned are handed out first. The pointer is only a hint: the claim files decide who has a repo, so nobody can get the same one,
3. for each repo: builds and tests it, takes its listed contracts, writes the specs (Groq), generates (Gemini automatically, the other four as copy-paste prompts), measures gas, optimizes, measures again,
4. pushes your results and the repo's status after every repo,
5. prints the values it got for these repos at the end: tests passed, deployment gas and test gas of every version.

**The run waits for you where it needs you.** It first does everything it can by itself. Then, in the same window, it asks for the answers it could not get:

1. **One prompt, all websites at once.** Most prompts are the same for every model. The run puts a prompt on your clipboard and names the websites. Open them in separate tabs, paste the prompt into a **new chat** in each, press Enter in the agent's window, and let them all write at the same time.
2. **Then copy the answers one by one**, in the order the run asks for them, and press Enter after each. The run warns you if you press Enter without copying a new answer.
3. **Gemini only when needed.** The run always tries the Gemini API first. Only the prompts it did not answer are left for you, to run at https://aistudio.google.com. **Choose the same model as in `config.toml` and set the temperature to 0.2**, so these answers are comparable with the ones from the API.
4. The run uses the answers, measures them, and asks for the next ones (the "optimize" prompts). Only when these repos are finished does it go on to new ones.

Type `s` to skip (the run does not ask for it again until the next `run`), `p` to copy the prompt again, and `q` to stop. Everything is saved, and `python agent.py run` continues where you stopped. Pick any `--n` you like: with `--n 1` you finish one repo at a time.

You can also paste outside a run:
```powershell
python agent.py paste                 # everything that is waiting, all websites together
python agent.py paste claude_web      # only one model
python agent.py run                   # continues your unfinished repos
```
A repo is marked `done` when every step is finished.

See the whole team's progress:
```powershell
python agent.py team
```
Example:
```
repos in the list: 135
  done: 37   skipped (don't build or no usable contract): 0   in progress: 18   not started: 80
next unclaimed repo: owner/name
contracts picked so far: 96
  Akhila           done: 12  claimed: 5
  ...
```

Good to know:
- **Can't continue for a while?** Run `python agent.py release` to give your unfinished repos back to the team.
- **Forgot?** A claim with no progress for 3 days (`stale_hours` in `config.toml`) is automatically taken over by the next person who runs `run`. Everything you already pushed is kept and reused.
- **Gemini is overloaded** (`HTTP 503`), out of quota, or you have no Gemini key: the agent tries once more after 10 seconds, then saves the prompt, prints `SKIPPED for now` and carries on with everything that doesn't need that answer. After 2 skipped prompts in a row it leaves the Gemini API alone for 10 minutes. Nothing is lost and it doesn't count against Gemini; the prompt waits for you at the end. Another model never answers in Gemini's place, because that would mix up the comparison. The same goes for the specs: if Groq fails, you can run them in the Groq playground.
- **Which answers were pasted?** The end of each run says how many came automatically and how many were pasted. The columns `answer_from` and `answer_model` in `results.csv` show it for every version, and `contracts.csv` shows what is still missing and why.
- **A free quota ran out** (e.g. Gemini's daily limit): the agent prints `STOP gemini for this run`, keeps going with the rest, and those repos stay `claimed` until a later `run`.
- **Don't edit files under `data/` by hand**; the agent commits them. Settings in `config.toml` are shared: change them only together, before you start, so everyone runs the same study.

---

## Step 7. Read the results

Anyone can make the combined tables and charts from everyone's pushed results:
```powershell
python agent.py report
```
**The one file to present or share is `reports/study-report.xlsx`.** It holds everything below in one Excel workbook: a Summary sheet with the headline numbers, the three charts, a README sheet on how each number is measured, and the full tables (Groups, Results, Repos, Contracts). Close it in Excel before you run `report` again, because Windows locks open files.

Everything goes into `reports/` (on your PC only, made fresh each time, so run `report` again after a `git pull` to get the newest numbers):

| File | What is in it |
|---|---|
| `reports/study-report.xlsx` | Everything in one file, to present or share. |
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

## Time and cost (235 programs, shared by 4 people)

Each program needs about 3 requests per compared model (generate, optimize the human code, optimize the model's own code; the last only when its version passed the tests), plus 1 spec.

| Model | How | Total for 235 programs | Per person (4 people) |
|---|---|---|---|
| Groq (specs) | automatic, free | ~235 requests | ~59, under a day |
| Gemini | automatic, free (~240/day per key) | ~700 requests | ~180, about a day |
| ChatGPT | copy-paste at chatgpt.com | ~700 pastes | ~180 pastes |
| Grok | copy-paste at grok.com | ~700 pastes | ~180 pastes |
| Claude Sonnet 5.6 | copy-paste at claude.ai | ~700 pastes | ~180 pastes |
| Claude Haiku 5.5 | copy-paste at claude.ai | ~700 pastes | ~180 pastes |

That is about 700 answers per person to paste back. Two of the three prompts per program are the same for all models, so you copy those once for all websites. If each answer takes about half a minute of your time, it is roughly **6 hours per person**; this is an estimate, nobody has timed it. The free chat plans limit how many messages you can send, so spread it over a few weeks. Everything else runs by itself. Cost: **$0**.

Repos that were finished with fewer models are completed first: the next `run` asks for the missing models before it claims new repos.

---

## Settings you may want to change (`config.toml`)

| Setting | Default | Meaning |
|---|---|---|
| `stale_hours` | 72 | After this long without progress, anyone can take over a claim. |
| `use_verified_list` | true | Use the list that comes with the agent. The settings marked (*) only matter when this is false. |
| `version` (Foundry) | `"0.3.0"` | The Foundry version everyone must have. |
| `min_passing_tests` | 3 | Minimum passing tests for a repo to count. |
| `per_repo` (*) | 4 | Up to this many tested contracts per repo. |
| `min_lines` / `max_lines` (*) | 40 / 600 | Contract size range. |
| `ai_cutoff` (*) | `"2022-11-30"` | Only code committed before this date is used. `"2022-06-21"` (Copilot general availability) is stricter but leaves fewer repos. |
| `min_stars` (*) | 3 | Lower it to find more pre-cutoff repos. |
| `generators` / `optimizers` | chatgpt_web, grok_web, claude_web, claude_haiku_web, gemini | Which models to compare. |
| `optimize_ai` | `"self"` | `"all"` lets every model optimize every model's code (3 times more calls). |
| `temperature` | 0.2 | Same for every model. |

To add another model (for example a local model through Ollama), add its key to `.env` and its name to `generators`; any OpenAI-compatible API works with a new `[providers.name]` block.

---

## Troubleshooting

| Problem | Fix |
|---|---|
| `'forge' not found` | Set the full path in `config.toml`: `forge = "C:/foundry/bin/forge.exe"` |
| `Filename too long` during clone | Run `git config --global core.longpaths true` and use a short folder like `C:\research` |
| `this study needs Foundry 0.3.0` | Do step 1c again, then open a new window. |
| `needs Node.js` | Do step 1d, open a new window, and run again. |
| `HTTP 503` or `SKIPPED for now` | The model is overloaded. The run carries on and asks you for that answer at the end, or run `python agent.py run` again later: it only asks for what is missing. |
| `HTTP 401` / `403` from a model | The key in `.env` is wrong or expired |
| Claude or ChatGPT says out of credit / quota | Add balance in the provider's console; finished work is kept |
| `paste` doesn't copy anything | Make sure Python was installed with "tcl/tk" (default on Windows). Otherwise the helper shows the prompt file path; open it, paste it, and save the answer in a file with the same name ending `.answer.md`. |
| `model not found` | Change `model` for that provider in `config.toml` |
| A stage seems stuck | It may be waiting out a rate limit (it prints the wait). Ctrl+C is always safe. |
| Want to start a stage over | Delete its output: e.g. `data/contracts/*/gen/groq.sol` to regenerate Groq's versions, or `data/contracts/*/measure/` to re-measure (or use `measure --force`). |
| Disk full | Delete the `work/` folder. Repos are re-cloned at the pinned commit when needed. |
| `could not claim repos` | The message shows what git said. `403` or `Permission denied` means GitHub did not accept your login for the team repo: accept the invite and sign in to the right GitHub account. Nothing was claimed, so it is safe to run again. |
| `git pull failed` / `git push kept failing` | Run `git status`. If you changed files by hand, undo that (`git checkout -- <file>`), then run again. Make sure you can push: `git push` should work without errors. |
| Someone has to stop for good | They run `python agent.py release`; their finished work stays. |
