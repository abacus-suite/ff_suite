"""Travel allowance endpoints: own claims, submission and manager approval."""
import calendar
from datetime import date as date_type

from odoo import fields, http
from odoo.http import request

from odoo.addons.ff_base.tools import to_iso

from .common import ApiError, api_route, note_rejection, ok, ref


def claim_data(claim, with_legs=False):
    data = {
        'id': claim.id,
        'employee': ref(claim.employee_id),
        'date': claim.date.isoformat(),
        'basis': claim.basis,
        'distance_km': claim.distance_km,
        'rate_per_km': claim.rate_per_km,
        'amount': claim.amount,
        'currency': claim.currency_id.name,
        'reference': claim.ff_reference or None,
        'state': claim.state,
        'estimated': claim.estimated,
        'visit_count': claim.visit_count,
        'policy': ref(claim.policy_id),
    }
    if 'odometer_km' in claim._fields:
        data.update(travel_data(claim))
    if with_legs:
        data['legs'] = [{
            'name': line.name,
            'km': line.distance_km,
            'estimated': line.estimated,
        } for line in claim.line_ids]
    return data


def travel_data(claim):
    """The meter, the tracked distance and the split by route, as the Travel Allowance form shows them."""
    import json
    try:
        beats = json.loads(claim.split_json or '[]')
    except ValueError:
        beats = []
    return {
        'odometer': {
            'opening': claim.odometer_opening or None, 'closing': claim.odometer_closing or None,
            'km': None if claim.odometer_na else claim.odometer_km, 'na': bool(claim.odometer_na),
        },
        'geo_km': claim.geo_km,
        'own': {'km': claim.own_km, 'rate': claim.own_rate, 'amount': claim.own_amount},
        'other': {'km': claim.other_km, 'rate': claim.other_rate, 'amount': claim.other_amount},
        'beats': beats,
        'paid_on': 'tracked' if claim.odometer_na else 'odometer',
    }


def _month_bounds(employee, month):
    """First and last day of a YYYY-MM month; the current month when empty."""
    if month:
        try:
            year, number = (int(part) for part in str(month).split('-')[:2])
            first = date_type(year, number, 1)
        except (ValueError, TypeError):
            raise ApiError('month must be YYYY-MM.')
    else:
        first = employee._ff_today().replace(day=1)
    return first, date_type(first.year, first.month, calendar.monthrange(first.year, first.month)[1])


class FieldForceAllowanceApi(http.Controller):

    @api_route('/api/v1/allowances', methods=('GET',))
    def allowances(self, employee, month=None, **kw):
        first, last = _month_bounds(employee, month)
        claims = request.env['ff.allowance.claim'].sudo().search([
            ('employee_id', '=', employee.id), ('date', '>=', first), ('date', '<=', last),
        ], order='date desc')
        payable = claims.filtered(lambda c: c.state != 'rejected')
        return ok({
            'month': first.strftime('%Y-%m'),
            'total_km': round(sum(payable.mapped('distance_km')), 2),
            'total_amount': round(sum(payable.mapped('amount')), 2),
            'currency': claims[:1].currency_id.name or employee.company_id.currency_id.name,
            'approved_amount': round(sum(claims.filtered(lambda c: c.state == 'approved').mapped('amount')), 2),
            'claims': [claim_data(c) for c in claims],
        })

    @api_route('/api/v1/allowances/<int:claim_id>', methods=('GET',))
    def allowance(self, employee, claim_id, **kw):
        claim = request.env['ff.allowance.claim'].sudo().browse(claim_id).exists()
        if not claim or (claim.employee_id != employee and claim.employee_id not in employee._ff_subordinates()):
            raise ApiError('Allowance not found.', 404, 'not_found')
        return ok(claim_data(claim, with_legs=True))

    @api_route('/api/v1/allowances/<int:claim_id>/submit', methods=('POST',))
    def submit(self, employee, claim_id, **kw):
        claim = request.env['ff.allowance.claim'].sudo().browse(claim_id).exists()
        if not claim or claim.employee_id != employee:
            raise ApiError('Allowance not found.', 404, 'not_found')
        claim.action_submit()
        return ok(claim_data(claim))

    @api_route('/api/v1/allowances/to-approve', methods=('GET',), manager=True)
    def to_approve(self, employee, **kw):
        Claim = request.env['ff.allowance.claim']
        claims = Claim.sudo().search([
            ('employee_id', 'in', employee._ff_approval_scope('allowance').ids), ('state', '=', 'submitted'),
        ], order='date desc')
        # An approval flow decides the queue when one is configured.
        if hasattr(Claim, 'ff_waiting_for') and employee.user_id:
            mine = Claim.ff_waiting_for(employee.user_id)
            claims = (claims.filtered(lambda claim: not claim.approval_line_ids) | mine)
        return ok([claim_data(c, with_legs=True) for c in claims])

    @api_route('/api/v1/approvals/allowance/<int:claim_id>/<string:decision>', methods=('POST',), manager=True)
    def decide(self, employee, claim_id, decision, **kw):
        if decision not in ('approve', 'reject'):
            raise ApiError('decision must be "approve" or "reject".')
        claim = request.env['ff.allowance.claim'].sudo().browse(claim_id).exists()
        if not claim or claim.employee_id not in employee._ff_approval_scope('allowance'):
            raise ApiError('Allowance not found.', 404, 'not_found')
        claim._ff_decide_as(employee, decision == 'approve')
        note_rejection(claim, decision == 'approve', employee)
        return ok(claim_data(claim))

    @api_route('/api/v1/travel/day', methods=('GET',))
    def travel_day(self, employee, date=None, **kw):
        """One day's travel: the meter, the tracked distance, own route and other route km, and the amount."""
        try:
            day = fields.Date.to_date(date) if date else employee._ff_today()
        except ValueError:
            raise ApiError('date must be YYYY-MM-DD.')
        if day > employee._ff_today():
            raise ApiError('Choose today or an earlier day.')
        claim = request.env['ff.allowance.claim']._ff_compute_travel(employee, day)
        return ok(dict(claim_data(claim), can_submit=claim.state in ('draft', 'rejected') and claim.distance_km > 0))

    @api_route('/api/v1/travel/submit', methods=('POST',))
    def travel_submit(self, employee, **kw):
        from .common import body
        try:
            day = fields.Date.to_date(body().get('date'))
        except ValueError:
            raise ApiError('date must be YYYY-MM-DD.')
        if not day or day > employee._ff_today():
            raise ApiError('Choose today or an earlier day.')
        try:
            claim = request.env['ff.allowance.claim'].ff_submit_travel(employee, day)
        except Exception as error:  # noqa: BLE001 - shown to the person as it is
            raise ApiError(str(error), 400, 'invalid')
        return ok(claim_data(claim))

    @api_route('/api/v1/allowances/today', methods=('GET',))
    def today(self, employee, **kw):
        """Draft allowance of the current day, recalculated on the fly."""
        claim = request.env['ff.allowance.claim']._ff_compute(employee, employee._ff_today())
        return ok({
            'server_time': to_iso(fields.Datetime.now()),
            'claim': claim_data(claim, with_legs=True) if claim else None,
        })
