import { parseAbi } from 'viem'

export const PAD3_KEEPER_ABI = parseAbi([
  'function arenaCount() view returns (uint64)',
  'function canSettleArena(uint64 arenaId) view returns (bool)',
  'function settleArena(uint64 arenaId)',
  'function tokenCount() view returns (uint256)',
  'function allTokens(uint256 index) view returns (address)',
  'function tryBuy(address token, address trader, uint256 amount, uint256 funds) view returns (address tokenManager, address quote, uint256 estimatedAmount, uint256 estimatedCost, uint256 estimatedFee, uint256 amountMsgValue, uint256 amountApproval, uint256 amountFunds)',
])

export const PREGATE_KEEPER_ABI = parseAbi([
  'function pools(address token) view returns (uint8 state, address quote, uint40 openAt, uint32 depositorCount, uint256 totalDeposited, uint256 totalSpent, uint256 overflowRefund, uint256 sharesRemaining, uint256 tokensRemaining)',
  'function canExecute(address token) view returns (bool)',
  'function needsRefundFlip(address token) view returns (bool)',
  'function execute(address token, uint256 minTokensOut)',
])

export const CLAIM_FACTORY_KEEPER_ABI = parseAbi([
  'function modules() view returns (address[])',
])

export const CLAIM_MODULE_KEEPER_ABI = parseAbi([
  'function previewWork() view returns (bool due, uint256 minOut)',
  'function work(uint256 minOut)',
])
