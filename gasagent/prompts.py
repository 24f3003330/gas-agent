"""All prompts in one place, so they stay identical across models (report them in the paper)."""

SYSTEM = "You are an expert Solidity engineer. Follow the instructions exactly."

SPEC = """Write a precise natural-language specification of the Solidity contract below, detailed
enough that another engineer could re-implement it from scratch WITHOUT seeing the code.

Cover:
1. Purpose of the contract in two or three sentences.
2. State it keeps (what is stored, not how).
3. For every public/external function and the constructor: what it does, who may call it,
   every condition that makes it revert (quote exact revert strings and custom error names),
   state changes, events emitted (with arguments), return values, and edge cases.
{extra}4. Math details: rounding direction, overflow expectations, fees, decimals.
5. How it interacts with other contracts it imports or calls.

Rules: do NOT include Solidity code or pseudo-code. Do not mention gas or optimization.
Answer in plain text with numbered sections.

Contract `{name}`:
```solidity
{code}
```"""

GENERATE = """Implement the Solidity contract described by the specification below.

Hard requirements (the project's existing test-suite will be run against your file):
- Output ONE complete Solidity file.
- Use exactly this pragma line: {pragma}
- You may use only these imports (same paths, add nothing else):
{imports}
- The contract must be named `{name}` and keep EXACTLY this external interface: the same
  inheritance, constructor parameters, public/external function names, parameter types,
  return types, visibility and mutability, the same public state variables (getters),
  events, custom errors, structs and enums:
```solidity
{skeleton}
```
{extra}- Revert with exactly the error names / revert strings the specification lists.
- How you implement the logic internally is up to you. Write production-quality code.

Specification:
{spec}

Reply with the full file in a single ```solidity code block and nothing else."""

OPTIMIZE = """Optimize the Solidity contract below to use less gas (both deployment and function calls).

Hard requirements (the project's existing test-suite will be run against your file):
- Behavior must stay exactly the same, including revert conditions, revert strings,
  custom errors, events and their arguments, return values and the order of state changes
  that other contracts can observe.
- Keep the same pragma line, imports, contract name, inheritance, constructor parameters,
  public/external function signatures, public state variables (getters), events, errors,
  structs and enums.
{extra}- Do not use inline assembly unless it is clearly safe.

Contract `{name}`:
```solidity
{code}
```

Reply with the full optimized file in a single ```solidity code block and nothing else."""


# Added only for libraries, abstract contracts and contracts that others inherit from ("" otherwise).
SPEC_INTERNALS = """   Do the same for every internal function and modifier, and name the internal state
   variables, because other contracts in the project use them.
"""

GENERATE_INTERNALS = """- Other contracts in the project inherit from or call into this code, so also keep the internal
  functions, modifiers and internal state variables shown above, with the same names, parameters
  and `virtual`/`override` keywords, and keep it a `{kind}`.
"""

OPTIMIZE_INTERNALS = """- Other contracts in the project inherit from or call into this code, so also keep all internal
  functions, modifiers and internal state variables, with the same names and signatures.
"""
