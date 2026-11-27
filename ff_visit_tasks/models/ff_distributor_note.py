"""Credit and debit note demands raised from the field.

Two situations, both about stock the company is answerable for but never sees:

* damaged or expired bottles at an outlet - a **credit note** demand, so the
  outlet or its distributor is made good for them;
* samples taken from a distributor's stock, or from an outlet whose distributor
  then replaces them free - a **debit note** against that distributor, who must
  not be left paying for pieces that were given away.

They are demands, not accounting entries: approval happens later, in the
office, and the field must never be stopped from recording what it found.
"""
from odoo import api, fields, models
from odoo.exceptions import AccessError, UserError


class FfDistributorNote(models.Model):
    _name = 'ff.distributor.note'
    _description = 'Credit / Debit Note Demand'
    _inherit = ['mail.thread']
    _order = 'date desc, id desc'

    name = fields.Char(default=lambda self: self.env._('New'), copy=False, readonly=True)
    kind = fields.Selection([('credit', 'Credit Note'), ('debit', 'Debit Note')],
                            required=True, index=True, tracking=True)
    distributor_id = fields.Many2one('res.partner', string='Distributor', index=True, tracking=True,
                                     domain=[('ff_is_distributor', '=', True)])
    partner_id = fields.Many2one('res.partner', string='Outlet', index=True,
                                 help='The outlet this is about, when there is one.')
    employee_id = fields.Many2one('hr.employee', string='Raised by', required=True, index=True,
                                  ondelete='cascade')
    team_id = fields.Many2one(related='employee_id.ff_team_id', store=True)
    task_log_id = fields.Many2one('ff.task.log', string='Task', ondelete='set null', index=True)
    demand_id = fields.Many2one('ff.demand', string='Free Demand', ondelete='set null',
                                help='The free-bottles demand raised with it, when there is one.')
    date = fields.Datetime(default=fields.Datetime.now, required=True, index=True)
    reason = fields.Char()
    source = fields.Selection([
        ('foc', 'Free Goods (FOC)'), ('sample', 'Samples'), ('damage', 'Damaged / Expired'),
        ('margin', 'Margin Difference'), ('other', 'Other'),
    ], string='Raised For', default='other', required=True, index=True, tracking=True)
    visit_id = fields.Many2one(related='task_log_id.visit_id', string='Visit', store=True)
    currency_id = fields.Many2one(related='company_id.currency_id')
    amount = fields.Monetary(string='Value', compute='_compute_total', store=True)
    line_ids = fields.One2many('ff.distributor.note.line', 'note_id', string='Products')
    quantity_total = fields.Float(compute='_compute_total', store=True)
    company_id = fields.Many2one('res.company', required=True, default=lambda self: self.env.company)
    state = fields.Selection([('pending', 'Waiting for Approval'), ('approved', 'Approved'),
                              ('rejected', 'Rejected')], default='pending', required=True,
                             index=True, tracking=True)
    decided_by_id = fields.Many2one('res.users', readonly=True, copy=False)
    decided_at = fields.Datetime(readonly=True, copy=False)
    move_id = fields.Many2one('account.move', string='Credit Note', readonly=True, copy=False, tracking=True)

    @api.depends('line_ids.quantity', 'line_ids.subtotal')
    def _compute_total(self):
        for note in self:
            note.quantity_total = sum(note.line_ids.mapped('quantity'))
            note.amount = sum(note.line_ids.mapped('subtotal'))

    @api.depends('name', 'distributor_id', 'partner_id')
    def _compute_display_name(self):
        for note in self:
            who = note.distributor_id.name or note.partner_id.name or ''
            note.display_name = '%s - %s' % (note.name, who)

    @api.model_create_multi
    def create(self, vals_list):
        for vals in vals_list:
            if vals.get('name', self.env._('New')) == self.env._('New'):
                code = 'ff.distributor.note.%s' % vals.get('kind', 'credit')
                vals['name'] = self.env['ir.sequence'].sudo().next_by_code(code) or '/'
        notes = super().create(vals_list)
        notes._ff_settle_new()
        return notes

    def _ff_settle_new(self):
        """A note just raised (or sent again). By default nobody approves it: it goes on to the accounts team, who
        review and post it, and the manager is told so as to review it. The setting can ask for approval instead."""
        pending = self.filtered(lambda n: n.state == 'pending')
        manual = self.env['ir.config_parameter'].sudo().get_param('ff_base.note_review') == 'manual'
        # With nobody to credit there is nothing to create yet: such a note waits to be completed.
        ready = self.browse() if manual else pending.filtered(lambda n: n.move_id or n.distributor_id or n.partner_id)
        if ready:
            ready.sudo().write({'state': 'approved', 'decided_at': fields.Datetime.now()})
            for note in ready:
                note.message_post(body=self.env._('Sent to the accounts team; the manager reviews it.'))
                note._ff_approved_effects()
            ready._ff_notify_manager(review=True)
        (pending - ready)._ff_notify_manager()

    def _ff_drop_stock_moves(self):
        """The stock recorded in Dealer Hub for these notes, taken back (a note cancelled or moved elsewhere)."""
        if 'l4e.dealer.stock.move' in self.env and self:
            self.env['l4e.dealer.stock.move'].sudo().search([('reference', 'in', self.mapped('name'))]).unlink()

    def ff_withdraw(self):
        """The distributor turned the goods down: a note not yet posted is cancelled, with its draft credit note."""
        for note in self.sudo().filtered(lambda n: n.state != 'rejected'):
            move = note.move_id
            if move and move.state == 'posted':
                continue
            if move and move.state == 'draft':
                move.write({'ff_approval_state': 'rejected'})
                move.button_cancel()
            note._ff_drop_stock_moves()
            note.write({'state': 'rejected'})
            note.message_post(body=self.env._('The distributor rejected the demand: the note is cancelled.'))

    def _ff_notify_manager(self, review=False):
        if 'ff.notification' not in self.env:
            return
        for note in self:
            manager = note.employee_id.parent_id
            if manager:
                self.env['ff.notification'].sudo().ff_push(
                    title=self.env._('Note to Review') if review else self.env._('Note to Approve'),
                    body=self.env._('%(who)s raised %(kind)s note %(name)s (%(symbol)s%(amount).2f)',
                                    who=note.employee_id.name,
                                    kind=note.kind,
                                    name=note.name,
                                    symbol=note.currency_id.symbol or '₹',
                                    amount=note.amount),
                    kind='info' if review else 'approval',
                    employee=manager,
                    record=note,
                )

    def _ff_approved_effects(self):
        """What approval does. A field credit note already waiting in Accounting (a sample collection) is only cleared
        for the accounts team to post; any other note makes its posted credit note now."""
        for note in self:
            move = note.move_id
            if move and move.ff_approval_state:
                move.sudo().write({'ff_approval_state': 'approved'})
                note.message_post(body=self.env._('Approved: the accounts team can now post the credit note.'))
            elif not move and 'account.move' in self.env:
                note._create_account_credit_note()
            note._create_dealer_stock_moves()

    @api.model
    def ff_sample_credit(self, employee, rows, *, distributor=None, partner=None, reason=None, task_log=None,
                         demand=None):
        """A sample collection: a draft Credit Note in Accounting for the distributor (or, with none yet, the outlet),
        and the manager's approval request beside it. Accounts cannot post it until the manager approves."""
        Product = self.env['product.product'].sudo()
        lines = []
        for row in rows or []:
            product = Product.browse(int(row.get('product_id') or 0)).exists()
            try:
                quantity = float(row.get('qty') or 0)
            except (TypeError, ValueError):
                continue
            if product and quantity > 0:
                price = product.ff_distributor_price(distributor) if distributor else product.ff_field_price(partner or None)
                lines.append((product, quantity, price))
        if not lines:
            return self.browse()
        company = employee.sudo().company_id
        billed = distributor or partner
        move = False
        if billed and 'account.move' in self.env:
            move = self.env['account.move'].sudo().with_company(company).create(
                self._ff_sample_move_vals(billed, lines, reason, task_log, demand, employee, company))
        return self.sudo().create({
            'kind': 'credit', 'source': 'sample', 'company_id': company.id,
            'distributor_id': distributor.id if distributor else False,
            'partner_id': partner.id if partner else False,
            'employee_id': employee.id, 'reason': reason or False,
            'task_log_id': task_log.id if task_log else False, 'demand_id': demand.id if demand else False,
            'move_id': move.id if move else False,
            'line_ids': [(0, 0, {'product_id': p.id, 'quantity': q, 'price_unit': pr}) for p, q, pr in lines],
        })

    @api.model
    def _ff_sample_move_vals(self, billed, lines, reason, task_log, demand, employee, company):
        parts = ['Samples', ('Demand %s' % demand.name) if demand else '',
                 ('Task %s' % task_log.name) if task_log else '', ('Raised by %s' % employee.name)]
        return {
            'move_type': 'out_refund', 'partner_id': billed.sudo().commercial_partner_id.id or billed.id,
            'company_id': company.id, 'invoice_date': fields.Date.context_today(self),
            'invoice_origin': (task_log.name if task_log else False) or (demand.name if demand else False),
            'ref': ('Samples - %s' % reason) if reason else 'Samples',
            'narration': ' | '.join(x for x in parts if x), 'ff_approval_state': 'pending',
            'invoice_line_ids': [(0, 0, {
                'product_id': p.id, 'quantity': q, 'price_unit': pr, 'product_uom_id': p.uom_id.id,
                'name': '%s - samples' % p.display_name}) for p, q, pr in lines],
        }

    def ff_sample_reassign(self, distributor):
        """The demand goes to a distributor (the same one again, or another): its credit note takes that distributor's
        name and rates and goes back to draft, waiting for the manager."""
        for note in self.sudo().filtered(lambda n: n.source == 'sample' and n.move_id and n.move_id.state != 'posted'):
            move = note.move_id
            if move.state == 'cancel':
                move.button_draft()
            lines = []
            for line in note.line_ids:
                price = line.product_id.ff_distributor_price(distributor)
                line.price_unit = price
                lines.append((line.product_id, line.quantity, price))
            vals = self._ff_sample_move_vals(distributor, lines, note.reason, note.task_log_id, note.demand_id,
                                             note.employee_id, note.company_id)
            for key in ('move_type', 'company_id', 'invoice_date'):
                vals.pop(key)
            vals['invoice_line_ids'] = [(5, 0, 0)] + vals['invoice_line_ids']
            move.write(vals)
            note.write({'distributor_id': distributor.id, 'state': 'pending', 'decided_by_id': False,
                        'decided_at': False})
            note.message_post(body=self.env._('Sent to %s: the credit note is in their name, in draft.',
                                              distributor.display_name))
            note._ff_drop_stock_moves()
            note._ff_settle_new()

    def ff_sample_cancel(self):
        """The distributor rejected the demand: the draft credit note is cancelled with it."""
        self.filtered(lambda n: n.source == 'sample' and n.move_id.state == 'draft').ff_withdraw()

    @api.model
    def ff_raise(self, employee, kind, rows, *, distributor=None, partner=None, reason=None,
                 task_log=None, demand=None, source=None):
        """Raise a demand for a note from product rows ``[{product_id, qty}]``."""
        Product = self.env['product.product'].sudo()
        lines = []
        for row in rows or []:
            product = Product.browse(int(row.get('product_id') or 0)).exists()
            try:
                quantity = float(row.get('qty') or 0)
            except (TypeError, ValueError):
                continue
            if product and quantity > 0:
                lines.append((0, 0, {'product_id': product.id, 'quantity': quantity}))
        if not lines:
            return self.browse()
        return self.sudo().create({
            'kind': kind,
            'source': source or (('sample' if kind == 'debit' else 'damage') if task_log else 'other'),
            'company_id': employee.sudo().company_id.id,
            'distributor_id': distributor.id if distributor else False,
            'partner_id': partner.id if partner else False,
            'employee_id': employee.id,
            'reason': reason or False,
            'task_log_id': task_log.id if task_log else False,
            'demand_id': demand.id if demand else False,
            'company_id': employee.company_id.id,
            'line_ids': lines,
        })

    def _ff_check_decider(self):
        if self.env.context.get('ff_skip_decider'):
            return
        if not self.env.user.has_group('ff_base.group_ff_manager'):
            raise AccessError(self.env._('Only a manager can decide on this.'))

    def ff_decide_as(self, employee, approve):
        """A manager approves or rejects a note from the app: only for somebody in their team."""
        for note in self:
            if note.employee_id not in employee._ff_approval_scope('note'):
                raise AccessError(self.env._('This note is not from your team.'))
        records = self.with_context(ff_skip_decider=True)
        return records.action_approve() if approve else records.action_reject()

    def ff_approval_payload(self):
        self.ensure_one()
        return {
            'id': self.id, 'name': self.name, 'kind': self.kind, 'source': self.source,
            'source_label': dict(self._fields['source'].selection).get(self.source, ''),
            'employee': {'id': self.employee_id.id, 'name': self.employee_id.name},
            'distributor': {'id': self.distributor_id.id, 'name': self.distributor_id.name} if self.distributor_id else None,
            'outlet': {'id': self.partner_id.id, 'name': self.partner_id.name} if self.partner_id else None,
            'demand': self.demand_id.name or None, 'reason': self.reason or None,
            'date': self.date.isoformat() if self.date else None,
            'amount': self.amount, 'currency': self.currency_id.name, 'quantity': self.quantity_total,
            'lines': [{'product': l.product_id.display_name, 'qty': l.quantity, 'rate': l.price_unit,
                       'subtotal': l.subtotal} for l in self.line_ids],
        }

    def action_approve(self):
        self._ff_decide('approved')

    def action_reject(self):
        self._ff_decide('rejected')

    def _create_account_credit_note(self):
        self.ensure_one()
        if self.move_id or 'account.move' not in self.env:
            return self.move_id

        partner = self.distributor_id.commercial_partner_id or self.distributor_id or self.partner_id.commercial_partner_id or self.partner_id
        if not partner:
            raise UserError(self.env._('Please specify a distributor or customer for %s before approving.', self.display_name))

        lines = []
        for line in self.line_ids:
            if line.quantity <= 0:
                continue
            lines.append((0, 0, {
                'product_id': line.product_id.id,
                'quantity': line.quantity,
                'price_unit': line.price_unit,
                'product_uom_id': line.uom_id.id or line.product_id.uom_id.id,
                'name': '%s - %s' % (line.product_id.display_name, self.name),
            }))

        if not lines and self.amount:
            lines.append((0, 0, {
                'name': '%s (%s)' % (self.name, self.reason or self.source),
                'quantity': 1.0,
                'price_unit': self.amount,
            }))

        note_date = self.date.date() if self.date else fields.Date.context_today(self)
        ref_text = '%s (%s)' % (self.name, self.reason) if self.reason else self.name
        # What it is about, on the document itself: the demand, the outlet and who raised it in the field.
        narration = ' | '.join(x for x in (
            dict(self._fields['source'].selection).get(self.source), ('Demand %s' % self.demand_id.name) if self.demand_id else '',
            ('Outlet: %s' % self.partner_id.name) if self.partner_id else '',
            ('Raised by %s' % self.employee_id.name) if self.employee_id else '') if x)
        move = self.env['account.move'].sudo().with_company(self.company_id).create({
            'move_type': 'out_refund',
            'partner_id': partner.id,
            'company_id': self.company_id.id,
            'invoice_date': note_date,
            'invoice_date_due': note_date,
            'invoice_origin': self.name,
            'ref': ref_text,
            'narration': narration,
            'invoice_line_ids': lines,
            # Approved by the manager, left in draft for the accounts team to review and post by hand.
            'ff_approval_state': 'approved',
        })
        self.sudo().write({'move_id': move.id})
        self.message_post(body=self.env._(
            'Draft Credit Note created in Accounting, manager approved: the accounts team will review and post it.'))
        return move

    def action_view_credit_note(self):
        self.ensure_one()
        return {
            'type': 'ir.actions.act_window',
            'name': self.env._('Credit Note'),
            'res_model': 'account.move',
            'res_id': self.move_id.id,
            'view_mode': 'form',
            'target': 'current',
        }

    def _create_dealer_stock_moves(self):
        self.ensure_one()
        if 'l4e.dealer.stock.move' not in self.env or not self.distributor_id:
            return
        Move = self.env['l4e.dealer.stock.move'].sudo()
        created_moves = []
        for line in self.line_ids:
            if line.quantity <= 0:
                continue
            if Move.search_count([
                ('distributor_id', '=', self.distributor_id.id),
                ('product_id', '=', line.product_id.id),
                ('reference', '=', self.name),
            ]):
                continue
            m = Move.create({
                'distributor_id': self.distributor_id.id,
                'product_id': line.product_id.id,
                'date': self.date or fields.Datetime.now(),
                'kind': 'return',
                'quantity': line.quantity,
                'reference': self.name,
                'partner_id': self.partner_id.id if self.partner_id else False,
                'company_id': self.company_id.id,
                'entered_by': self.employee_id.name or 'Credit/Debit Note',
                'note': self.reason or (dict(self._fields['source'].selection).get(self.source) if 'source' in self._fields else ''),
            })
            created_moves.append(m)
        if created_moves:
            self.message_post(body=self.env._('Stock OUT move(s) recorded in Dealer Hub for %s.') % self.distributor_id.display_name)
        return created_moves

    def action_sync_stock_moves(self):
        for note in self:
            if note.state == 'approved':
                note._create_dealer_stock_moves()
        return True

    def _ff_decide(self, state):
        self._ff_check_decider()
        for note in self:
            if note.state != 'pending':
                raise UserError(self.env._('%s has already been decided.', note.display_name))
        self.sudo().write({'state': state, 'decided_by_id': self.env.uid,
                           'decided_at': fields.Datetime.now()})
        if state == 'approved':
            self._ff_approved_effects()
        else:
            for note in self.filtered(lambda n: n.move_id and n.move_id.state == 'draft' and n.move_id.ff_approval_state):
                note.move_id.sudo().write({'ff_approval_state': 'rejected'})
                note.move_id.sudo().button_cancel()


class FfDistributorNoteLine(models.Model):
    _name = 'ff.distributor.note.line'
    _description = 'Credit / Debit Note Product'

    note_id = fields.Many2one('ff.distributor.note', required=True, ondelete='cascade', index=True)
    product_id = fields.Many2one('product.product', required=True)
    quantity = fields.Float(digits=(16, 2), required=True)
    uom_id = fields.Many2one(related='product_id.uom_id', string='Unit')
    currency_id = fields.Many2one(related='note_id.currency_id')
    price_unit = fields.Monetary(string='Rate', help='What one unit is worth on this note.')
    subtotal = fields.Monetary(compute='_compute_subtotal', store=True)

    @api.depends('quantity', 'price_unit')
    def _compute_subtotal(self):
        for line in self:
            line.subtotal = line.quantity * line.price_unit

    @api.model_create_multi
    def create(self, vals_list):
        Note = self.env['ff.distributor.note'].sudo()
        Product = self.env['product.product'].sudo()
        for vals in vals_list:
            if vals.get('price_unit') is None and vals.get('product_id') and vals.get('note_id'):
                note = Note.browse(vals['note_id'])
                product = Product.browse(vals['product_id'])
                if note.kind == 'debit' and note.distributor_id:
                    vals['price_unit'] = product.ff_distributor_price(note.distributor_id)
                else:
                    vals['price_unit'] = product.ff_field_price(note.partner_id or None)
        return super().create(vals_list)

