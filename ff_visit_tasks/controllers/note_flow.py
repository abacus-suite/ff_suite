"""The two review lists on the manager's Approvals: Outlet to Distributor and Distributor to Kumbayah.

Each has three sections - Debit notes, Credit notes, and PO / invoices - and the manager only reads a document, opens its
PDF and marks it reviewed (a decision is not asked for here).

``GET /api/v1/notes/flow?flow=outlet_distributor|distributor_kumbayah`` answers ``{currency, debit, credit, po}`` and
``POST /api/v1/notes/flow/review {uuid, flow, section, id, reviewed}`` marks one reviewed.
"""
from datetime import timedelta

from odoo import fields
from odoo.http import request

from odoo.addons.ff_base.tools import to_iso
from odoo.addons.ff_mobile_api.controllers.common import ApiError, api_route, body, ok
from odoo.addons.ff_mobile_api.controllers.manager_helpers import mark_reviewed, reviewed_ids

from odoo import http

FLOWS = ('outlet_distributor', 'distributor_kumbayah')
SECTIONS = ('debit', 'credit', 'po')
DAYS = 90


def _party(record, kind):
    return {'name': (record.name if record else None) or '-', 'type': kind}


def _lines(note):
    return [{'product': line.product_id.display_name, 'code': line.product_id.product_tmpl_id.ff_code() or None,
             'qty': line.quantity, 'rate': line.price_unit, 'amount': line.subtotal} for line in note.line_ids]


def _note_row(note, reviewed):
    """One debit or credit note demand as a review row."""
    company = _party(note.company_id.partner_id, 'company')
    distributor = _party(note.distributor_id, 'distributor') if note.distributor_id else None
    outlet = _party(note.partner_id, 'outlet') if note.partner_id else None
    if note.partner_id and note.distributor_id:
        # Between an outlet and its distributor: a credit is the outlet's to give back, a debit the distributor's to give.
        sender, receiver = (outlet, distributor) if note.kind == 'credit' else (distributor, outlet)
    else:
        # Between the distributor and the company: the company credits the distributor, the distributor debits the company.
        sender, receiver = (company, distributor) if note.kind == 'credit' else (distributor, company)
    move = note.move_id
    outlet_partner = note.partner_id.sudo()
    linked = None
    if move:
        linked = {'id': move.id, 'name': move.name if move.name and move.name != '/' else 'Draft credit note',
                  'from': (sender or {}).get('name'), 'to': (receiver or {}).get('name'),
                  'pdf': '/api/v1/invoices/%d/pdf' % move.id}
    return {
        'id': note.id,
        'name': move.name if move and move.state == 'posted' and move.name else note.name,
        'date': to_iso(note.date),
        'party': (note.distributor_id or note.partner_id).name or '',
        'from': sender, 'to': receiver,
        'amount': note.amount, 'reviewed': reviewed,
        'raised_by': note.employee_id.name or None,
        'raised_for': (note.partner_id or note.distributor_id).name or None,
        'scheme': outlet_partner.ff_scheme_id.name if outlet_partner and 'ff_scheme_id' in outlet_partner._fields
        and outlet_partner.ff_scheme_id else None,
        'margin': outlet_partner.ff_margin if outlet_partner and 'ff_margin' in outlet_partner._fields
        and outlet_partner.ff_margin else None,
        'description': note.reason or None,
        'status': dict(note._fields['state'].selection).get(note.state),
        'lines': _lines(note),
        'pdf': '/api/v1/notes/%d/pdf' % note.id,
        'linked': linked,
    }


def _po_rows_outlet(env, team, since, reviewed):
    """Outlet POs: the demands the team raised on a distributor for an outlet."""
    if 'ff.demand' not in env:
        return []
    rows = []
    for demand in env['ff.demand'].sudo().search([
            ('employee_id', 'in', team.ids), ('state', '!=', 'cancelled'), ('distributor_id', '!=', False),
            ('date', '>=', since)], order='date desc', limit=100):
        rows.append({
            'id': demand.id, 'name': demand.name, 'date': to_iso(demand.date),
            'party': demand.distributor_id.name or '',
            'from': _party(demand.partner_id, 'outlet'), 'to': _party(demand.distributor_id, 'distributor'),
            'amount': demand.amount_total, 'reviewed': demand.id in reviewed,
            'raised_by': demand.employee_id.name or None, 'raised_for': demand.partner_id.name or None,
            'scheme': demand.partner_id.ff_scheme_id.name if 'ff_scheme_id' in demand.partner_id._fields
            and demand.partner_id.ff_scheme_id else None,
            'margin': demand.partner_id.ff_margin if 'ff_margin' in demand.partner_id._fields
            and demand.partner_id.ff_margin else None,
            'description': demand.note or None,
            'status': demand.state,
            'lines': [{'product': l.product_id.display_name, 'code': l.product_id.product_tmpl_id.ff_code() or None,
                       'qty': l.quantity, 'rate': l.price_unit, 'amount': l.subtotal} for l in demand.line_ids],
            'pdf': '/api/v1/demands/%d/pdf' % demand.id, 'linked': None,
        })
    return rows


def _po_rows_distributor(env, team, since, reviewed):
    """Distributor POs to the company: the sale orders the team took from distributors, with their invoices."""
    rows = []
    for order in env['sale.order'].sudo().search([
            ('ff_employee_id', 'in', team.ids), ('state', '!=', 'cancel'), ('date_order', '>=', since),
            ('partner_id.ff_category_type', '=', 'distributor')], order='date_order desc', limit=100):
        invoice = order.invoice_ids.filtered(lambda m: m.move_type == 'out_invoice' and m.state != 'cancel')[:1]
        rows.append({
            'id': order.id, 'name': order.name, 'date': to_iso(order.date_order),
            'party': order.partner_id.name or '',
            'from': _party(order.partner_id, 'distributor'), 'to': _party(order.company_id.partner_id, 'company'),
            'amount': order.amount_total, 'reviewed': order.id in reviewed,
            'raised_by': order.ff_employee_id.name or None, 'raised_for': order.partner_id.name or None,
            'scheme': None, 'margin': None, 'description': order.note or None,
            'status': dict(order._fields['state'].selection).get(order.state),
            'lines': [{'product': l.product_id.display_name, 'code': l.product_id.product_tmpl_id.ff_code() or None,
                       'qty': l.product_uom_qty, 'rate': l.price_unit, 'amount': l.price_subtotal}
                      for l in order.order_line if not l.display_type],
            'pdf': '/api/v1/orders/%d/pdf' % order.id,
            'linked': {'id': invoice.id, 'name': invoice.name, 'from': order.company_id.name,
                       'to': order.partner_id.name, 'pdf': '/api/v1/invoices/%d/pdf' % invoice.id} if invoice else None,
        })
    return rows


class FieldForceNoteFlowApi(http.Controller):

    @api_route('/api/v1/notes/flow', methods=('GET',), manager=True)
    def flow(self, employee, flow=None, **kw):
        if flow not in FLOWS:
            raise ApiError('flow must be outlet_distributor or distributor_kumbayah.', 400, 'invalid')
        env = request.env
        team = employee._ff_subordinates()
        since = fields.Datetime.now() - timedelta(days=DAYS)
        notes = env['ff.distributor.note'].sudo().search([
            ('employee_id', 'in', team.ids), ('date', '>=', since), ('state', '!=', 'rejected')], order='date desc', limit=300)
        # Between an outlet and its distributor (the note names an outlet), or between a distributor and the company.
        in_flow = notes.filtered(lambda n: bool(n.partner_id and n.distributor_id) == (flow == 'outlet_distributor'))
        out = {'currency': employee.company_id.currency_id.name}
        for section, kind in (('debit', 'debit'), ('credit', 'credit')):
            done = reviewed_ids(env, employee, 'ff.distributor.note', section)
            out[section] = [_note_row(n, n.id in done) for n in in_flow if n.kind == kind]
        done_po = reviewed_ids(env, employee, 'ff.demand' if flow == 'outlet_distributor' else 'sale.order', 'po')
        out['po'] = (_po_rows_outlet if flow == 'outlet_distributor' else _po_rows_distributor)(env, team, since, done_po)
        return ok(out)

    @api_route('/api/v1/notes/flow/review', methods=('POST',), manager=True)
    def review(self, employee, **kw):
        data = body()
        flow, section = data.get('flow'), data.get('section')
        if flow not in FLOWS or section not in SECTIONS:
            raise ApiError('Say which list the document is in.', 400, 'invalid')
        try:
            res_id = int(data.get('id'))
        except (TypeError, ValueError):
            raise ApiError('id is required.', 400, 'invalid')
        model = ('ff.distributor.note' if section in ('debit', 'credit')
                 else ('ff.demand' if flow == 'outlet_distributor' else 'sale.order'))
        record = request.env[model].sudo().browse(res_id).exists()
        if not record:
            raise ApiError('Document not found.', 404, 'not_found')
        mark_reviewed(request.env, employee, model, record.id, section)
        return ok({'id': record.id, 'reviewed': True})
