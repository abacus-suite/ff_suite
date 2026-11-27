"""Time off signed off by the approval chain, when one is configured for it.

Without a flow for Time Off nothing changes: Odoo's own leave approval runs as
before. With one, the request waits for each approver in turn - in Odoo or in
the app - and only the last "approve" validates the leave.
"""
from odoo import SUPERUSER_ID, api, fields, models
from odoo.exceptions import UserError


class FfApprovalFlow(models.Model):
    _inherit = 'ff.approval.flow'

    document = fields.Selection(selection_add=[('hr.leave', 'Time Off')], ondelete={'hr.leave': 'cascade'})


class HrLeave(models.Model):
    _name = 'hr.leave'
    _inherit = ['hr.leave', 'ff.approvable.mixin']

    def _ff_chain_pending(self):
        return self.filtered(lambda leave: leave.approval_line_ids.filtered(lambda line: line.state == 'pending'))

    def _ff_start_approval(self):
        """A manager who works only in the app has no Odoo login for the chain to wait on. The chain would skip them
        and hand the request straight to HR (or skip every step), so such a request takes the plain route instead:
        the manager in the app first, then HR as the leave type asks."""
        self.ensure_one()
        flow = self.env['ff.approval.flow'].ff_flow_for(self)
        first = flow.step_ids.sorted('sequence')[:1] if flow else flow
        if first and first.approver_kind == 'manager' and not first._ff_approvers_for(self.employee_id) \
                and self.employee_id.sudo()._ff_approvers_for('leave'):
            self.approval_line_ids.unlink()
            return False
        return super()._ff_start_approval()

    @api.model_create_multi
    def create(self, vals_list):
        leaves = super().create(vals_list)
        for leave in leaves.filtered(lambda l: l.state == 'confirm'):
            leave.sudo()._ff_start_approval()
        return leaves

    def write(self, vals):
        if vals.get('state') in ('validate1', 'validate') and not self.env.context.get('ff_chain_finished'):
            # The manager signs before HR: nothing marks a request approved while a step of its chain is open.
            for leave in self.filtered(lambda l: l.state in ('confirm', 'draft')):
                if leave.sudo()._ff_chain_pending():
                    raise UserError(self.env._(
                        'The manager has to approve %s before HR can. Approve it from its approval steps.',
                        leave.display_name))
        result = super().write(vals)
        if vals.get('state') in ('validate', 'refuse', 'cancel'):
            # Decided by someone outside the chain: its unanswered steps are closed, not left waiting.
            self.sudo().approval_line_ids.filtered(lambda line: line.state == 'pending').write({'state': 'skipped'})
        return result

    # -- the end of the chain: Odoo's own approval, all the way ------------
    def _ff_set_decision(self, approve, approver_user=False):
        # The chain has already checked who may sign, and the app has no Odoo user of its own: Odoo's approval is
        # applied by the system, which Odoo's officer checks accept.
        for leave in self.with_user(SUPERUSER_ID).with_context(ff_chain_finished=True):
            if approve:
                two_levels = leave.holiday_status_id.leave_validation_type == 'both'
                signed = len(leave.approval_line_ids.filtered(lambda line: line.state == 'approved'))
                if leave.state == 'confirm':
                    # check_state=False: a "both" leave stops at the first approval; the system user's rights would
                    # otherwise give both at once.
                    leave.action_approve(check_state=False)
                # With two levels, one signature is only the first: HR still give the second approval.
                if leave.state == 'validate1' and not (two_levels and signed < 2):
                    leave.action_approve()
            elif leave.state not in ('refuse', 'cancel'):
                leave.action_refuse()

    def _ff_notify_owner(self, approved, note=''):
        """A first approval is not the final one: the employee is not told the leave is approved while HR have yet
        to decide."""
        self.ensure_one()
        if approved and self.sudo().state == 'validate1':
            if 'ff.notification' in self.env:
                self.env['ff.notification'].sudo().ff_push(
                    employee=self.employee_id, title=self.env._('Leave: first approval'),
                    body=self.env._('%s was approved by the manager and now waits for HR.', self.display_name),
                    kind='info', record=self)
            return None
        return super()._ff_notify_owner(approved, note)

    # -- Odoo's buttons step through the chain instead of skipping it -----
    def action_approve(self, *args, **kwargs):
        if self.env.context.get('ff_chain_finished'):
            return super().action_approve(*args, **kwargs)
        chained = self._ff_chain_pending()
        for leave in chained:
            leave._ff_decide_step(self.env.user, True)
        rest = self - chained
        return super(HrLeave, rest).action_approve(*args, **kwargs) if rest else True

    def action_validate(self, *args, **kwargs):
        if self.env.context.get('ff_chain_finished'):
            return super().action_validate(*args, **kwargs)
        chained = self._ff_chain_pending()
        for leave in chained:
            leave._ff_decide_step(self.env.user, True)
        rest = self - chained
        for leave in rest.filtered(lambda l: l.state == 'confirm'
                                   and l.holiday_status_id.leave_validation_type == 'both'):
            raise UserError(self.env._('The manager has to approve %s before HR can.', leave.display_name))
        return super(HrLeave, rest).action_validate(*args, **kwargs) if rest else True

    def action_refuse(self, *args, **kwargs):
        if self.env.context.get('ff_chain_finished'):
            return super().action_refuse(*args, **kwargs)
        chained = self._ff_chain_pending()
        for leave in chained:
            leave._ff_decide_step(self.env.user, False)
        rest = self - chained
        return super(HrLeave, rest).action_refuse(*args, **kwargs) if rest else True

    def _ff_approval_payload(self):
        """With a chain, the steps are the chain's: who, and where it stands."""
        lines = self.sudo().approval_line_ids.sorted('sequence')
        # No chain, or one that nobody could be found for while the request still waits: the real steps are shown.
        if not lines or (self.state in ('draft', 'confirm', 'validate1')
                         and all(line.state == 'skipped' for line in lines)):
            return super()._ff_approval_payload()
        return {
            'source': 'chain',
            'label': 'Approval flow: %d step%s' % (len(lines), '' if len(lines) == 1 else 's'),
            'steps': [{
                'name': line.name,
                'approver': line.user_id.name or '',
                # A request already decided outside the chain (in Odoo, or by HR) has nothing left to wait for.
                'state': 'skipped' if line.state == 'pending' and self.state in ('validate', 'refuse', 'cancel')
                else {'approved': 'done', 'rejected': 'rejected'}.get(line.state, line.state),
                'decided_at': fields.Datetime.to_string(line.decided_at) if line.decided_at else None,
                'note': line.note or '',
            } for line in lines],
        }

    # -- the app ----------------------------------------------------------
    def ff_decide_as(self, employee, approve, reason=''):
        self.ensure_one()
        if self._ff_chain_pending():
            self._ff_decide_step(employee.user_id, approve, reason)
            return self.sudo()
        return super().ff_decide_as(employee, approve, reason)

    @api.model
    def ff_to_approve(self, employee):
        """Leaves in a chain go to whoever the chain is waiting for; the rest to the manager as before."""
        user = employee.user_id
        plain = [row for row in super().ff_to_approve(employee)
                 if not self.sudo().browse(row['id'])._ff_chain_pending()]
        if not user:
            return plain
        lines = self.env['ff.approval.line'].sudo().search([
            ('res_model', '=', self._name), ('state', '=', 'pending'),
                '|', ('user_id', '=', user.id), ('extra_user_ids', 'in', user.id)])
        waiting = []
        for line in lines:
            leave = line._ff_document()
            current = leave.approval_line_ids.sorted('sequence').filtered(lambda row: row.state == 'pending')[:1]
            if leave and current == line and leave.state in ('confirm', 'validate1'):
                payload = leave.ff_app_payload()
                payload['approval_step'] = '%s (%d of %d)' % (line.name, leave.approval_step + 1, leave.approval_total)
                waiting.append(payload)
        known = {row['id'] for row in plain}
        return plain + [row for row in waiting if row['id'] not in known]
