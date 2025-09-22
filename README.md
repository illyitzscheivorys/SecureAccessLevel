# PrivateAccessLevel — Encrypted Access Grading (0/1/2) 🔐🎚️

A compact Solidity + FHEVM example that computes an **access tier (0 / 1 / 2)** from **encrypted inputs**. Callers submit `tenureYears` and `factor` as ciphertexts; the contract evaluates `score = tenureYears × factor` *under encryption* and returns **only the final tier** — either **privately to the caller** or **publicly to everyone**, depending on the entrypoint.

---

## Highlights

* 🧳 **Encrypted inputs only** — `externalEuint64` values are imported on‑chain via `FHE.fromExternal(...)` with Relayer attestation.
* 🧮 **On‑chain FHE evaluation** — compute `score` and compare against owner‑defined thresholds `T1` and `T2` using `FHE.ge` + nested `FHE.select` → `2`, `1`, or `0`.
* 🔓 **Two disclosure modes**

  * `evaluateAccessPrivate` → result decryptable **only** by the caller (Relayer **userDecrypt** + EIP‑712).
  * `evaluateAccessPublic` → result is **publicly decryptable** by anyone (Relayer **publicDecrypt**).
* ⚙️ **Owner governance** — thresholds can be updated at runtime with invariants (`T2 > T1 > 0`).
* 🔔 **Event with handle** — `AccessEvaluated(user, levelHandle, isPublic)` allows UIs to grab the ciphertext handle straight from logs.
* 🚫 **No FHE in views** — all homomorphic work happens in state‑changing functions only.

---

## Tech Stack

* **Solidity** `^0.8.24`
* **Zama FHEVM** `@fhevm/solidity/lib/FHE.sol` + `SepoliaConfig`
* **Relayer SDK (JS)** `@zama-fhe/relayer-sdk` (CDN)
* **Ethers** v6.15.0 (ESM)
* **Network**: Sepolia testnet (`11155111`)
* **Relayer**: `https://relayer.testnet.zama.cloud`
* **KMS (Sepolia)**: `0x1364cBBf2cDF5032C47d8226a6f6FBD2AFCDacAC`

> Only official Zama libraries/SDK are used (no deprecated packages).

---

## Quick Start

**Prereqs**: Node.js 18+, MetaMask with test ETH, static dev server **with COOP/COEP** (WASM workers).

```bash
npm install
npx hardhat compile

# deploy to Sepolia
npx hardhat run scripts/deploy.ts --network sepolia
```

After deploying, set `CONTRACT_ADDRESS` in your frontend and serve the SPA:

```bash
node server.js
# open http://localhost:3000
```

---

## How It’s Used

1. **Owner config** — set thresholds during deployment (`constructor(t1, t2)`) and later via `setThresholds(t1, t2)`.

2. **Caller flow** — the UI encrypts two `uint64` inputs (`tenureYears`, `factor`) and calls one of:

* `evaluateAccessPrivate(hTenure, hFactor, proof)` → decryptable only by the caller.
* `evaluateAccessPublic(hTenure, hFactor, proof)` → publicly decryptable result.

3. **Read & decrypt** — parse the `AccessEvaluated` event to obtain `levelHandle`, then decrypt with Relayer according to the mode.

> Tier semantics: return **2** if `score ≥ T2`, **1** if `T1 ≤ score < T2`, else **0\`**.

---

## Frontend Flow (Relayer SDK)

**Encrypt inputs**

```ts
import { initSDK, createInstance, SepoliaConfig } from "@zama-fhe/relayer-sdk";

await initSDK();
const relayer = await createInstance({ ...SepoliaConfig, network: window.ethereum, relayerUrl: RELAYER_URL });

const buf = relayer.createEncryptedInput(CONTRACT_ADDRESS, user);
buf.add64(tenureYears); // uint64
buf.add64(factor);      // uint64
const { handles, inputProof } = await buf.encrypt();
// handles[0] → tenure, handles[1] → factor
```

**Private result (userDecrypt)**

```ts
const tx = await contract.evaluateAccessPrivate(handles[0], handles[1], inputProof);
const rcpt = await tx.wait();
const topic = contract.interface.getEvent("AccessEvaluated").topicHash;
const { levelHandle } = contract.interface.parseLog(rcpt.logs.find(l => l.topics[0] === topic)).args;

const kp = relayer.generateKeypair();
const start = Math.floor(Date.now()/1000).toString();
const days = "7";
const eip712 = relayer.createEIP712(kp.publicKey, [CONTRACT_ADDRESS], start, days);
const sig = await signer.signTypedData(
  eip712.domain,
  { UserDecryptRequestVerification: eip712.types.UserDecryptRequestVerification },
  eip712.message,
);
const out = await relayer.userDecrypt(
  [{ handle: levelHandle, contractAddress: CONTRACT_ADDRESS }],
  kp.privateKey, kp.publicKey, sig, [CONTRACT_ADDRESS], await signer.getAddress(), start, days
);
const level = Number(out[levelHandle]); // 0 | 1 | 2
```

**Public result (publicDecrypt)**

```ts
const tx = await contract.evaluateAccessPublic(handles[0], handles[1], inputProof);
const rcpt = await tx.wait();
const topic = contract.interface.getEvent("AccessEvaluated").topicHash;
const { levelHandle } = contract.interface.parseLog(rcpt.logs.find(l => l.topics[0] === topic)).args;

const out = await relayer.publicDecrypt([{ handle: levelHandle, contractAddress: CONTRACT_ADDRESS }]);
const level = Number(out[levelHandle]);
```

---

## Contract Overview

**File:** `contracts/PrivateAccessLevel.sol`

* **Ownership**: `owner`, `transferOwnership`.
* **Thresholds**: `_T1`, `_T2` (`uint64`), invariants `T2 > T1 > 0`, `ThresholdsUpdated` event.
* **Evaluation**: import inputs → `score = tenure × factor` → compare with `T1`, `T2` → select `euint8` level → ACL (`allowThis`, `allow`), and optionally `makePubliclyDecryptable`.

### Public Interface

```solidity
function version() external pure returns (string memory);
function getThresholds() external view returns (uint64 t1, uint64 t2);
function setThresholds(uint64 t1, uint64 t2) external; // onlyOwner
function transferOwnership(address newOwner) external;  // onlyOwner
function evaluateAccessPrivate(externalEuint64 tenureYearsExt, externalEuint64 factorExt, bytes calldata proof)
  external returns (euint8 levelCt);
function evaluateAccessPublic(externalEuint64 tenureYearsExt, externalEuint64 factorExt, bytes calldata proof)
  external returns (euint8 levelCt);
```

### Events

* `ThresholdsUpdated(uint64 t1, uint64 t2)`
* `AccessEvaluated(address indexed user, bytes32 levelHandle, bool isPublic)`

---

## Testing Tips

* Exercise boundary cases: `score = T1−1`, `T1`, `T2−1`, `T2`.
* Ensure `tenure × factor` fits `uint64`; clamp UI inputs if needed.
* For private mode, verify the EIP‑712 includes the correct **contract address** and is still valid.
* Use a `staticCall` to sanity‑check before sending the state‑changing tx.

---

## Project Layout

```bash
.
├─ index.html
├─ contracts/
│  └─ PrivateAccessLevel.sol
├─ server.js
├─ scripts/, tasks/, test/
├─ package.json
└─ README.md
```

---

## Security Notes

* Inputs and intermediate values remain encrypted; only the **final tier** is revealed (privately or publicly per method).
* Demo code — not audited. Never commit private keys or seed phrases.
* For stronger abuse prevention (rate limits, allowlists), complement with off‑chain controls.

---

## Frontend Constants

* `CONTRACT_ADDRESS` — deployed contract address
* `RELAYER_URL` — `https://relayer.testnet.zama.cloud`
* `KMS_ADDRESS` — Sepolia KMS (`0x1364...cAC`)
* Chain ID — **Sepolia (11155111)**

---

## References

* Zama **FHEVM Solidity** Library
* Zama **Relayer SDK** Guides (public vs user decrypt, EIP‑712 flow)
* Zama Protocol / Whitepaper
* Ethers v6 (ESM)

---

## License

MIT — see `LICENSE`.

