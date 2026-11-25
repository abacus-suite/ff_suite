from odoo import api, fields, models, tools

ROUTING = [
    ('manager', 'Manager'),
    ('reporting', 'Immediate Reporting Person'),
    ('both', 'Both (either can approve)'),
]

# code, name, sequence, when it is created, why, fixed to HR
APPROVAL_TYPES = [
    ('expense', 'Expense Claim', 'The employee sends an expense claim.', 'Money spent on the job is paid back only after a first check.', False),
    ('allowance', 'Travel Allowance', 'The employee sends a travel allowance claim.', 'Distance and amount are checked before it is paid.', False),
    ('da', 'Daily Allowance', 'The employee sends a daily allowance claim.', 'Days worked away are checked before the allowance is paid.', False),
    ('payment_request', 'Payment Request', 'The employee asks for a payment to be made.', 'Money leaves the company only after approval.', False),
    ('regularisation', 'Attendance Regularisation', 'The employee asks to correct a missed or wrong attendance.', 'The attendance record changes only when the approver agrees.', False),
    ('leave', 'Leave Request', 'The employee applies for leave.', 'The approver confirms the team can cover the days (first level).', False),
    ('leave_cancel', 'Leave Cancellation', 'The employee asks to cancel a leave that was already approved.', 'An approved leave is given back only with approval.', False),
    ('overtime', 'Overtime', 'The employee sends overtime hours (first level).', 'The approver confirms the hours worked and may reduce them.', False),
    ('collection', 'Money Handed Over (Deposit)', 'The employee hands over or deposits collected money.', 'Cash and cheques are confirmed before they are counted as banked.', False),
    ('return', 'Goods Return', 'The employee records goods returned by an outlet.', 'Stock and credit change only after approval.', False),
    ('note', 'Debit / Credit Note', 'The employee raises a debit, credit or sample-collection note.', 'A note is posted in accounts only after the manager approves.', False),
    ('beat', 'New Beat', 'The employee draws a new beat in the app.', 'A beat is used for planning only after approval.', False),
    ('onboarding', 'New Outlet / Distributor', 'The employee onboards a new outlet or distributor.', 'A new customer is accepted only after the details are checked.', False),
    ('contact_access', 'Contact Access', 'The employee asks to see a contact that is not theirs.', 'Contacts are shared only when the approver allows it.', False),
    ('leave_hr', 'Leave - HR approval', 'A leave passes the first approval and needs HR.', 'HR gives the final decision. Fixed: cannot be changed.', True),
    ('overtime_hr', 'Overtime - HR approval', 'Overtime passes the first approval and needs HR.', 'HR gives the final decision. Fixed: cannot be changed.', True),
]


class FfApprovalRoute(models.Model):
    """Who receives each kind of approval: the manager, the immediate reporting person, or both at the same time."""
    _name = 'ff.approval.route'
    _description = 'Approval Routing'
    _order = 'sequence, id'

    sequence = fields.Integer(default=10)
    code = fields.Char(required=True, index=True, readonly=True)
    name = fields.Char(string='Approval', required=True, readonly=True)
    when_created = fields.Text(string='When it is created', readonly=True)
    why = fields.Text(string='Why', readonly=True)
    hr_fixed = fields.Boolean(string='HR (fixed)', readonly=True,
                              help='HR approvals always go to HR and cannot be re-routed.')
    routing = fields.Selection(ROUTING, string='Goes to', default='manager', required=True,
                               help='Manager: the employee\'s Manager. Immediate Reporting Person: the person named on the '
                                    'employee. Both: both receive it at the same time and either one can approve.')
    active = fields.Boolean(default=True)

    _code_unique = models.Constraint('UNIQUE(code)', 'Each approval type exists once.')

    @api.model
    @tools.ormcache('code')
    def _ff_routing_cached(self, code):
        from odoo.tools.sql import table_exists
        if not table_exists(self.env.cr, self._table):
            return 'manager'  # before the module upgrade creates the table
        route = self.sudo().search([('code', '=', code)], limit=1)
        return 'manager' if (not route or route.hr_fixed) else route.routing

    @api.model
    def ff_routing(self, code):
        return self._ff_routing_cached(code) if code else 'manager'

    def _ff_set_routing(self, routing):
        self.filtered(lambda r: not r.hr_fixed).write({'routing': routing})
        return True

    def action_route_manager(self):
        return self._ff_set_routing('manager')

    def action_route_reporting(self):
        return self._ff_set_routing('reporting')

    def action_route_both(self):
        return self._ff_set_routing('both')

    def write(self, vals):
        self.env.registry.clear_cache()
        return super().write(vals)

    @api.model
    def _ff_seed(self):
        """Create the approval types that are missing (kept apart from XML so new types appear on upgrade)."""
        have = set(self.sudo().with_context(active_test=False).search([]).mapped('code'))
        for index, (code, name, when, why, fixed) in enumerate(APPROVAL_TYPES, 1):
            if code not in have:
                self.sudo().create({'code': code, 'name': name, 'when_created': when, 'why': why,
                                    'hr_fixed': fixed, 'sequence': index * 10})
