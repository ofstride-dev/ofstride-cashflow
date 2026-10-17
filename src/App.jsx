import { Navigate, Route, Routes } from 'react-router-dom'
import { CashflowAuthProvider } from './context/CashflowAuthContext'
import { useCashflowAuth } from './context/CashflowAuthContext'
import { canViewFinancialWorkspace } from './auth/cashflowPermissions'
import CashflowProtectedRoute from './components/CashflowProtectedRoute'
import CashflowLayout from './components/cashflow/CashflowLayout'
import CashflowDashboard from './components/cashflow/CashflowDashboard'
import CashflowLogin from './pages/cashflow/CashflowLogin'
import CashflowOnboarding from './pages/cashflow/CashflowOnboarding'
import CashflowCompanyProfile from './pages/cashflow/CashflowCompanyProfile'
import CashflowResetPassword from './pages/cashflow/CashflowResetPassword'

import AccountsPayable from './components/cashflow/AccountsPayable'
import AccountsReceivable from './components/cashflow/AccountsReceivable'
import BankStatementReconcile from './components/cashflow/BankStatementReconcile'
import TallySync from './pages/cashflow/TallySync'
import GstrReconcile from './pages/cashflow/GstrReconcile'

import MyExpenses from './pages/expenses/MyExpenses'
import SubmitExpense from './pages/expenses/SubmitExpense'
import ExpenseDetail from './pages/expenses/ExpenseDetail'
import AdminExpenseQueue from './pages/expenses/AdminExpenseQueue'
import AdminInvites from './pages/expenses/AdminInvites'
import AcceptInvite from './pages/expenses/AcceptInvite'

function CashflowLandingRoute() {
  const { profile } = useCashflowAuth();
  return canViewFinancialWorkspace(profile)
    ? <CashflowDashboard />
    : <Navigate to="/cashflow/expense" replace />;
}

function App() {
  return (
    <CashflowAuthProvider>
      <Routes>
        {/* Auth / public routes */}
        <Route path="/login" element={<CashflowLogin />} />
        <Route path="/cashflow/login" element={<CashflowLogin />} />
        <Route path="/cashflow/expense/login" element={<CashflowLogin />} />
        <Route path="/reset-password" element={<CashflowResetPassword />} />
        <Route path="/cashflow/reset-password" element={<CashflowResetPassword />} />
        <Route path="/invite/accept" element={<AcceptInvite />} />

        {/* Setup and invite routes must be reachable before a company exists. */}
        <Route
          element={
            <CashflowProtectedRoute allowWithoutCompany>
              <CashflowLayout />
            </CashflowProtectedRoute>
          }
        >
          <Route path="/onboarding" element={<CashflowOnboarding />} />
          <Route path="/cashflow/expense/onboarding" element={<CashflowOnboarding />} />
          <Route path="/company/profile" element={<CashflowProtectedRoute adminOnly><CashflowCompanyProfile /></CashflowProtectedRoute>} />
          <Route path="/cashflow/expense/company-profile" element={<CashflowProtectedRoute adminOnly><CashflowCompanyProfile /></CashflowProtectedRoute>} />
        </Route>

        {/* Invite acceptance can be completed before the user has a company. */}
        <Route path="/cashflow/expense/accept-invite" element={<AcceptInvite />} />

        {/* Protected app routes */}
        <Route
          element={
            <CashflowProtectedRoute>
              <CashflowLayout />
            </CashflowProtectedRoute>
          }
        >
          {/* Employee landing */}
          <Route path="/dashboard" element={<CashflowLandingRoute />} />
          <Route path="/cashflow/dashboard" element={<CashflowProtectedRoute financialOnly><CashflowDashboard /></CashflowProtectedRoute>} />

          {/* Cashflow modules */}
          <Route path="/ap" element={<CashflowProtectedRoute><AccountsPayable /></CashflowProtectedRoute>} />
          <Route path="/cashflow/ap" element={<CashflowProtectedRoute><AccountsPayable /></CashflowProtectedRoute>} />
          <Route path="/ar" element={<CashflowProtectedRoute><AccountsReceivable /></CashflowProtectedRoute>} />
          <Route path="/cashflow/ar" element={<CashflowProtectedRoute><AccountsReceivable /></CashflowProtectedRoute>} />
          {/* Petty Cash was retired; preserve old bookmarks by routing claims to the portal. */}
          <Route path="/petty-cash" element={<Navigate to="/cashflow/expense" replace />} />
          <Route path="/cashflow/pettycash" element={<Navigate to="/cashflow/expense" replace />} />
          <Route path="/reconcile" element={<CashflowProtectedRoute financialOnly><BankStatementReconcile /></CashflowProtectedRoute>} />
          <Route path="/cashflow/reconcile" element={<CashflowProtectedRoute financialOnly><BankStatementReconcile /></CashflowProtectedRoute>} />
          <Route path="/tally-sync" element={<CashflowProtectedRoute financialOnly><TallySync /></CashflowProtectedRoute>} />
          <Route path="/cashflow/tally-sync" element={<CashflowProtectedRoute financialOnly><TallySync /></CashflowProtectedRoute>} />
          <Route path="/gstr-reconcile" element={<CashflowProtectedRoute financialOnly><GstrReconcile /></CashflowProtectedRoute>} />
          <Route path="/cashflow/gstr-reconcile" element={<CashflowProtectedRoute financialOnly><GstrReconcile /></CashflowProtectedRoute>} />

          {/* Expenses */}
          <Route path="/expenses" element={<MyExpenses />} />
          <Route path="/cashflow/expense" element={<MyExpenses />} />
          <Route path="/expenses/new" element={<SubmitExpense />} />
          <Route path="/cashflow/expense/new" element={<SubmitExpense />} />
          <Route path="/expenses/submit" element={<SubmitExpense />} />
          <Route path="/expenses/:id" element={<ExpenseDetail />} />
          <Route path="/cashflow/expense/:id" element={<ExpenseDetail />} />
          <Route path="/expenses/:id/edit" element={<SubmitExpense />} />
          <Route path="/cashflow/expense/:id/edit" element={<SubmitExpense />} />
          <Route path="/expenses/admin" element={<AdminExpenseQueue />} />
          <Route path="/cashflow/expense/admin" element={<CashflowProtectedRoute adminOnly><AdminExpenseQueue /></CashflowProtectedRoute>} />
          <Route path="/expenses/admin/invites" element={<CashflowProtectedRoute adminOnly><AdminInvites /></CashflowProtectedRoute>} />
          <Route path="/cashflow/invites" element={<CashflowProtectedRoute adminOnly><AdminInvites /></CashflowProtectedRoute>} />
          <Route path="/cashflow/expenses/admin/invites" element={<CashflowProtectedRoute adminOnly><AdminInvites /></CashflowProtectedRoute>} />

        </Route>

        {/* Redirects */}
        <Route path="/" element={<Navigate to="/dashboard" replace />} />
        <Route path="*" element={<Navigate to="/dashboard" replace />} />
      </Routes>
    </CashflowAuthProvider>
  )
}

export default App