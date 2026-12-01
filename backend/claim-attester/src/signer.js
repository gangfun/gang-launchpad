import { getAddress, verifyTypedData } from 'viem'
import { privateKeyToAccount } from 'viem/accounts'

export const CLAIM_TYPES = {
  ClaimAttestation: [
    { name: 'module', type: 'address' },
    { name: 'platform', type: 'uint8' },
    { name: 'targetIdHash', type: 'bytes32' },
    { name: 'claimant', type: 'address' },
    { name: 'proofUrlHash', type: 'bytes32' },
    { name: 'expiresAt', type: 'uint64' },
    { name: 'nonce', type: 'uint256' },
  ],
}

export function buildDomain(chainId, moduleAddress) {
  return {
    name: 'GangClaimModule',
    version: '1',
    chainId: BigInt(chainId),
    verifyingContract: getAddress(moduleAddress),
  }
}

/**
 * Signs an EIP-712 ClaimAttestation byte-for-byte compatible with GangClaimModule.requestClaim.
 */
export async function signClaimAttestation({
  privateKey,
  chainId,
  moduleAddress,
  platformId,
  targetIdHash,
  claimant,
  proofUrlHash,
  expiresAt,
  nonce,
}) {
  const account = privateKeyToAccount(privateKey)
  const domain = buildDomain(chainId, moduleAddress)
  const message = {
    module: getAddress(moduleAddress),
    platform: Number(platformId),
    targetIdHash,
    claimant: getAddress(claimant),
    proofUrlHash,
    expiresAt: BigInt(expiresAt),
    nonce: BigInt(nonce),
  }
  const signature = await account.signTypedData({
    domain,
    types: CLAIM_TYPES,
    primaryType: 'ClaimAttestation',
    message,
  })
  const ok = await verifyTypedData({
    address: account.address,
    domain,
    types: CLAIM_TYPES,
    primaryType: 'ClaimAttestation',
    message,
    signature,
  })
  if (!ok) throw new Error('self-verification of ClaimAttestation signature failed')
  return {
    attester: account.address,
    signature,
    domain: { ...domain, chainId: Number(chainId) },
    message: {
      ...message,
      expiresAt: Number(expiresAt),
      nonce: message.nonce.toString(),
    },
  }
}
