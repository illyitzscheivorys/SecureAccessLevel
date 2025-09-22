// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/* Официальная библиотека Zama */
import {FHE, ebool, euint8, euint64, externalEuint64} from "@fhevm/solidity/lib/FHE.sol";
/* Конфиг Sepolia — on-chain адреса KMS/Oracle/ACL */
import {SepoliaConfig} from "@fhevm/solidity/config/ZamaConfig.sol";

/**
 * @title PrivateAccessLevel (Multi-tier 0/1/2)
 * @notice Возвращает только уровень доступа (0/1/2), вычисленный приватно из зашифрованных критериев.
 *
 * Пример критерия: score = tenureYears * factor.
 * Пороги T1 < T2 задаёт владелец.
 *
 * Уровень:
 *  - 2, если score >= T2
 *  - 1, если T1 <= score < T2
 *  - 0, если score < T1
 *
 * Важно: все FHE-операции выполняются только в невьюховых функциях.
 */
contract PrivateAccessLevel is SepoliaConfig {
    /* ─── Ownable ─── */
    address public owner;
    modifier onlyOwner() {
        require(msg.sender == owner, "Not owner");
        _;
    }

    constructor(uint64 t1, uint64 t2) {
        require(t1 > 0, "T1 must be > 0");
        require(t2 > t1, "T2 must be > T1");
        owner = msg.sender;
        _T1 = t1;
        _T2 = t2;
        emit ThresholdsUpdated(t1, t2);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "Zero owner");
        owner = newOwner;
    }

    function version() external pure returns (string memory) {
        return "PrivateAccessLevel/1.0.1-sepolia";
    }

    /* ─── Пороги ─── */

    uint64 private _T1; // нижний порог
    uint64 private _T2; // верхний порог

    event ThresholdsUpdated(uint64 t1, uint64 t2);

    function setThresholds(uint64 t1, uint64 t2) external onlyOwner {
        require(t1 > 0, "T1 must be > 0");
        require(t2 > t1, "T2 must be > T1");
        _T1 = t1;
        _T2 = t2;
        emit ThresholdsUpdated(t1, t2);
    }

    function getThresholds() external view returns (uint64 t1, uint64 t2) {
        return (_T1, _T2);
    }

    /* ─── События ─── */
    event AccessEvaluated(address indexed user, bytes32 levelHandle, bool isPublic);

    /* ─── Логика ─── */

    /// @notice Приватная выдача — шифртекст уровня можно расшифровать (userDecrypt) только вызвавшему.
    function evaluateAccessPrivate(
        externalEuint64 tenureYearsExt,
        externalEuint64 factorExt,
        bytes calldata proof
    ) external returns (euint8 levelCt) {
        require(proof.length > 0, "Empty proof");

        // 1) Импорт зашифрованных входов
        euint64 tenure = FHE.fromExternal(tenureYearsExt, proof);
        euint64 factor = FHE.fromExternal(factorExt, proof);

        // 2) score = tenure * factor
        euint64 score = FHE.mul(tenure, factor);

        // 3) Сравнения с порогами
        ebool geT2 = FHE.ge(score, FHE.asEuint64(_T2));
        ebool geT1 = FHE.ge(score, FHE.asEuint64(_T1));

        // 4) Каскад FHE.select: 2 / 1 / 0
        euint8 level = FHE.select(geT2, FHE.asEuint8(2), FHE.select(geT1, FHE.asEuint8(1), FHE.asEuint8(0)));

        // 5) ACL: контракту разрешаем переиспользование (требование KMS для userDecrypt)
        FHE.allowThis(level);
        //     и даём право приватной дешифровки только вызывающему
        FHE.allow(level, msg.sender);

        emit AccessEvaluated(msg.sender, FHE.toBytes32(level), false);
        return level;
    }

    /// @notice Публичная выдача — любой сможет publicDecrypt(levelHandle).
    function evaluateAccessPublic(
        externalEuint64 tenureYearsExt,
        externalEuint64 factorExt,
        bytes calldata proof
    ) external returns (euint8 levelCt) {
        require(proof.length > 0, "Empty proof");

        euint64 tenure = FHE.fromExternal(tenureYearsExt, proof);
        euint64 factor = FHE.fromExternal(factorExt, proof);

        euint64 score = FHE.mul(tenure, factor);

        ebool geT2 = FHE.ge(score, FHE.asEuint64(_T2));
        ebool geT1 = FHE.ge(score, FHE.asEuint64(_T1));

        euint8 level = FHE.select(geT2, FHE.asEuint8(2), FHE.select(geT1, FHE.asEuint8(1), FHE.asEuint8(0)));

        // ACL: контракту — право переиспользования; делаем публично дешифруемым;
        //      для удобства также даём право вызывающему.
        FHE.allowThis(level);
        FHE.makePubliclyDecryptable(level);
        FHE.allow(level, msg.sender);

        emit AccessEvaluated(msg.sender, FHE.toBytes32(level), true);
        return level;
    }
}
