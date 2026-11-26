"""Expense Payment Request API: the company pays a vendor, against a tax invoice or a quotation."""
from odoo import http
from odoo.exceptions import AccessError, UserError
from odoo.http import request

from odoo.addons.ff_base.tools import to_iso
from odoo.addons.ff_mobile_api.controllers.clients import to_int
from odoo.addons.ff_mobile_api.controllers.common import ApiError, api_route, body, ok, ref


def request_data(rec):
    return {
        'id': rec.id,
        'name': rec.name,
        'category': ref(rec.category_id),
        'sub_category': ref(rec.sub_category_id),
        'amount': rec.amount,
        'currency': rec.currency_id.name,
        'document': rec.document,
        'state': rec.state,
        'date': to_iso(rec.date),
        'paid_on': to_iso(rec.paid_on),
        'invoice_due': to_iso(rec.invoice_due),
        'invoice_uploaded': bool(rec.invoice_uploaded) or rec.state == 'completed',
        'reason': rec.reject_reason or None,
        'note': rec.note or None,
    }


class FieldForceExpenseRequestsApi(http.Controller):

    @api_route('/api/v1/expense-requests', methods=('GET',))
    def listing(self, employee, **kw):
        rows = request.env['ff.expense.request'].sudo().search([('employee_id', '=', employee.id)], limit=100)
        return ok({'requests': [request_data(r) for r in rows]})

    @api_route('/api/v1/expense-requests/to-approve', methods=('GET',), manager=True)
    def to_approve(self, employee, **kw):
        """The payment requests waiting for this person's approval, before they go to accounts."""
        Request = request.env['ff.expense.request']
        if not hasattr(Request, 'ff_to_approve'):
            return ok([])
        rows = []
        for rec in Request.ff_to_approve(employee):
            data = request_data(rec)
            data['employee'] = ref(rec.employee_id)
            data['note'] = rec.note or None
            data['documents'] = request.env['ir.attachment'].sudo().search_count(
                [('res_model', '=', rec._name), ('res_id', '=', rec.id)])
            rows.append(data)
        return ok(rows)

    @api_route('/api/v1/expense-requests/<int:request_id>/decide', methods=('POST',), manager=True)
    def decide(self, employee, request_id, **kw):
        rec = request.env['ff.expense.request'].sudo().browse(request_id).exists()
        if not rec or not hasattr(rec, 'ff_decide_as'):
            raise ApiError('Request not found.', 404, 'not_found')
        data = body()
        approve = bool(data.get('approve'))
        reason = (data.get('reason') or '').strip()
        if not approve and not reason:
            raise ApiError('Give the reason for refusing.', 400, 'invalid')
        try:
            rec.ff_decide_as(employee, approve, reason)
        except (UserError, AccessError) as error:
            request.env.cr.rollback()
            raise ApiError(str(error), 400, 'invalid')
        return ok(request_data(rec))

    @api_route('/api/v1/expense-requests', methods=('POST',))
    def create(self, employee, **kw):
        data = body()
        Request = request.env['ff.expense.request'].sudo()
        uuid = data.get('uuid') if isinstance(data.get('uuid'), str) else None
        if uuid:
            again = Request.search([('client_uuid', '=', uuid), ('employee_id', '=', employee.id)], limit=1)
            if again:
                return ok(request_data(again), status=201)
        Category = request.env['ff.expense.category'].sudo()
        category = Category.browse(to_int(data.get('category_id'))).exists()
        if not category or category.parent_id:
            raise ApiError('Choose the expense category.')
        if category.employee_ids and employee not in category.employee_ids:
            raise ApiError('You do not have access to this expense category.')
        if category.department_ids and employee.department_id not in category.department_ids:
            raise ApiError('You do not have access to this expense category.')
        sub = Category.browse(to_int(data.get('sub_category_id'))).exists() if data.get('sub_category_id') else Category
        if sub and sub.parent_id != category:
            raise ApiError('That sub category does not belong to the category.')
        if sub and sub.employee_ids and employee not in sub.employee_ids:
            raise ApiError('You do not have access to this sub category.')
        if sub and sub.department_ids and employee.department_id not in sub.department_ids:
            raise ApiError('You do not have access to this sub category.')
        if category.child_ids and not sub:
            raise ApiError('Choose the sub category.')
        try:
            amount = float(data.get('amount'))
        except (TypeError, ValueError):
            raise ApiError('The amount must be a number.')
        if amount <= 0:
            raise ApiError('The amount must be more than zero.')
        document = data.get('document')
        if document not in ('tax_invoice', 'quotation'):
            raise ApiError('Choose tax invoice or quotation.')
        label = 'tax invoice' if document == 'tax_invoice' else 'quotation'
        if not data.get('photo'):
            raise ApiError('A photo of the %s is needed.' % label)
        vals = {
            'employee_id': employee.id, 'category_id': category.id, 'sub_category_id': sub.id or False,
            'amount': amount, 'document': document, 'client_uuid': uuid,
        }
        if data.get('date'):
            vals['date'] = data['date']
        try:
            rec = Request.create(vals)
            rec._ff_attach(data['photo'], label)
        except UserError as error:
            request.env.cr.rollback()
            raise ApiError(str(error), 400, 'invalid')
        return ok(request_data(rec), status=201)

    @api_route('/api/v1/expense-requests/<int:request_id>/invoice', methods=('POST',))
    def invoice(self, employee, request_id, **kw):
        rec = request.env['ff.expense.request'].sudo().browse(request_id).exists()
        if not rec or rec.employee_id != employee:
            raise ApiError('Request not found.', 404, 'not_found')
        try:
            rec.ff_upload_invoice(body().get('photo'))
        except UserError as error:
            request.env.cr.rollback()
            raise ApiError(str(error), 400, 'invalid')
        return ok(request_data(rec))

    @api_route('/api/v1/expense-requests/<int:request_id>/update', methods=('POST',))
    def update(self, employee, request_id, **kw):
        return self._resubmit(employee, request_id)

    @api_route('/api/v1/expense-requests/<int:request_id>/resubmit', methods=('POST',))
    def resubmit(self, employee, request_id, **kw):
        return self._resubmit(employee, request_id)

    def _resubmit(self, employee, request_id):
        rec = request.env['ff.expense.request'].sudo().browse(request_id).exists()
        if not rec or rec.employee_id != employee:
            raise ApiError('Request not found.', 404, 'not_found')
        if rec.state != 'rejected':
            raise ApiError('Only rejected requests can be resubmitted.', 400, 'invalid')
        data = body()
        Category = request.env['ff.expense.category'].sudo()
        vals = {}
        if data.get('category_id'):
            category = Category.browse(to_int(data.get('category_id'))).exists()
            if not category or category.parent_id:
                raise ApiError('Choose the expense category.')
            if category.employee_ids and employee not in category.employee_ids:
                raise ApiError('You do not have access to this expense category.')
            if category.department_ids and employee.department_id not in category.department_ids:
                raise ApiError('You do not have access to this expense category.')
            vals['category_id'] = category.id
            sub = Category.browse(to_int(data.get('sub_category_id'))).exists() if data.get('sub_category_id') else Category
            if sub and sub.parent_id != category:
                raise ApiError('That sub category does not belong to the category.')
            if sub and sub.employee_ids and employee not in sub.employee_ids:
                raise ApiError('You do not have access to this sub category.')
            if sub and sub.department_ids and employee.department_id not in sub.department_ids:
                raise ApiError('You do not have access to this sub category.')
            if category.child_ids and not sub:
                raise ApiError('Choose the sub category.')
            vals['sub_category_id'] = sub.id or False
        if data.get('amount') is not None:
            try:
                amount = float(data.get('amount'))
            except (TypeError, ValueError):
                raise ApiError('The amount must be a number.')
            if amount <= 0:
                raise ApiError('The amount must be more than zero.')
            vals['amount'] = amount
        if data.get('document'):
            if data['document'] not in ('tax_invoice', 'quotation'):
                raise ApiError('Choose tax invoice or quotation.')
            vals['document'] = data['document']
        if data.get('date'):
            vals['date'] = data['date']
        if 'note' in data:
            vals['note'] = data['note']

        try:
            rec.ff_resubmit(vals, photo=data.get('photo'))
        except (UserError, AccessError) as error:
            request.env.cr.rollback()
            raise ApiError(str(error), 400, 'invalid')
        return ok(request_data(rec))
