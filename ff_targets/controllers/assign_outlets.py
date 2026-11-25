"""Manager mode, Assign: outlets to the people who work them, and a merchandiser's bottles outlet by outlet."""
from odoo import fields, http
from odoo.http import request

from odoo.addons.ff_mobile_api.controllers.clients import client_domain, to_int
from odoo.addons.ff_mobile_api.controllers.common import ApiError, api_route, body, ok, ref
from odoo.addons.ff_mobile_api.controllers.manager_helpers import has_table, is_merchandiser


def _member(employee, member_id):
    person = request.env['hr.employee'].sudo().browse(to_int(member_id)).exists()
    if not person or person not in employee._ff_subordinates():
        raise ApiError('Choose someone in your team.', 400, 'invalid')
    return person


def _outlets(employee):
    """The outlets this manager can give out (not leads, not distributors)."""
    Partner = request.env['res.partner'].sudo()
    return Partner.search(client_domain(employee) + [('ff_category_type', '=', 'outlet'), ('active', '=', True)])


def _area(partner):
    return partner.ff_area_id.name if 'ff_area_id' in partner._fields and partner.ff_area_id else (partner.city or None)


class FieldForceAssignOutletsApi(http.Controller):

    @api_route('/api/v1/outlets/assignable', methods=('GET',), manager=True)
    def assignable(self, employee, territory_id=None, employee_id=None, **kw):
        """Every District / Territory (each tagged own or other for the person the outlets are for) and the outlets in
        the chosen one, each with who has it now.

        ``for=sales`` gives the outlets of the chosen District / Territory; ``for=merchandiser`` all outlets in reach.
        """
        who = kw.get('for')
        env = request.env
        person = env['hr.employee'].sudo().browse(to_int(employee_id)).exists() if employee_id else env['hr.employee']
        own = (person.ff_district_ids | person.ff_secondary_district_ids) if person and 'ff_district_ids' in person._fields             else env['ff.district']
        districts = env['ff.district'].sudo().search([])
        Partner = env['res.partner'].sudo()
        domain = [('ff_is_client', '=', True), ('ff_category_type', '=', 'outlet'), ('active', '=', True)]
        if territory_id:
            # Every outlet of the chosen territory, not only the ones in the manager's own reach: this is where
            # outlets of another territory are handed over.
            tid = to_int(territory_id)
            outlets = Partner.search(domain + ['|', ('ff_district_id', '=', tid), ('ff_secondary_district_ids', 'in', tid)])
        elif who == 'merchandiser':
            outlets = _outlets(employee)
        else:
            outlets = Partner.browse()
        rows = []
        for partner in outlets.sorted('name')[:1500]:
            holders = partner.ff_employee_ids
            if who == 'merchandiser':
                holders = holders.filtered(is_merchandiser)
            else:
                holders = holders.filtered(lambda e: not is_merchandiser(e))
            rows.append({
                'id': partner.id, 'name': partner.name, 'area': _area(partner),
                'city': partner.city or None,
                'category': partner.ff_outlet_category_id.name if 'ff_outlet_category_id' in partner._fields
                and partner.ff_outlet_category_id else (partner.ff_category_id.name or None),
                'assigned_to': ref(holders[:1]) if holders else None,
            })
        return ok({
            'territories': [{'id': d.id, 'name': d.name, 'district': d.state_id.name or None,
                             'own': (d in own) if person else None}
                            for d in districts.sorted('name')],
            'outlets': rows,
        })

    @api_route('/api/v1/outlets/assign', methods=('POST',), manager=True)
    def assign(self, employee, **kw):
        """Give outlets to a salesperson (``for: sales``) or to a merchandiser: they are added to the person's outlets."""
        data = body()
        person = _member(employee, data.get('employee_id'))
        kind_merch = data.get('for') == 'merchandiser'
        if kind_merch != is_merchandiser(person):
            raise ApiError('That person is %s: choose %s.' % (
                'a merchandiser' if is_merchandiser(person) else 'not a merchandiser',
                'someone for merchandisers' if kind_merch else 'someone for sales'), 400, 'invalid')
        ids = [to_int(i) for i in (data.get('partner_ids') or []) if to_int(i)]
        if not ids:
            raise ApiError('Choose at least one outlet.', 400, 'invalid')
        reachable = request.env['res.partner'].sudo().search([
            ('id', 'in', ids), ('ff_is_client', '=', True), ('ff_category_type', '=', 'outlet'), ('active', '=', True)])
        if not reachable:
            raise ApiError('None of those outlets is in your reach.', 400, 'invalid')
        since = data.get('from_date') or fields.Date.to_string(employee._ff_today())
        reachable.write({'ff_employee_ids': [(4, person.id)]})
        for partner in reachable:
            partner.message_post(body=request.env._('Assigned to %(who)s from %(date)s by %(by)s.',
                                                      who=person.name, date=since, by=employee.name))
        if 'ff.notification' in request.env:
            request.env['ff.notification'].sudo().ff_push(
                request.env._('Outlets assigned'),
                request.env._('%(n)s outlet(s) were given to you from %(date)s.', n=len(reachable), date=since),
                kind='info', employee=person)
        return ok({'assigned': len(reachable)})

    @api_route('/api/v1/merchandisers/<int:employee_id>/outlets', methods=('GET',), manager=True)
    def merchandiser_outlets(self, employee, employee_id, month=None, **kw):
        """The outlets a merchandiser works, with the bottles already set for the month."""
        person = _member(employee, employee_id)
        first = fields.Date.to_date(month).replace(day=1) if month else employee._ff_today().replace(day=1)
        partners = request.env['res.partner'].sudo().search([
            ('ff_employee_ids', 'in', person.ids), ('ff_is_client', '=', True), ('ff_category_type', '=', 'outlet')])
        # The bottles already set; none until the targets module has been upgraded on the server.
        targets = {t.partner_id.id: t.bottles for t in request.env['ff.merch.target'].sudo().search([
            ('employee_id', '=', person.id), ('month', '=', first)])} if has_table(request.env, 'ff.merch.target') else {}
        return ok({'employee': ref(person), 'month': first.isoformat(), 'outlets': [{
            'id': p.id, 'name': p.name, 'area': _area(p), 'bottles': targets.get(p.id)} for p in partners.sorted('name')]})

    @api_route('/api/v1/targets/assign-outlets', methods=('POST',), manager=True)
    def assign_outlet_targets(self, employee, **kw):
        """Bottles per outlet for a merchandiser's month; the person's monthly bottle target becomes their total."""
        data = body()
        person = _member(employee, data.get('employee_id'))
        first = fields.Date.to_date(data.get('month')).replace(day=1) if data.get('month') else \
            employee._ff_today().replace(day=1)
        rows = [r for r in (data.get('outlets') or []) if to_int(r.get('partner_id')) and to_int(r.get('bottles')) > 0]
        if not rows:
            raise ApiError('Enter the bottles for at least one outlet.', 400, 'invalid')
        if not has_table(request.env, 'ff.merch.target'):
            raise ApiError('Upgrade the Field Force Targets module on the server, then try again.', 503, 'upgrade_needed')
        Merch = request.env['ff.merch.target'].sudo()
        total = 0
        for row in rows:
            partner_id, bottles = to_int(row['partner_id']), to_int(row['bottles'])
            existing = Merch.search([('employee_id', '=', person.id), ('partner_id', '=', partner_id),
                                     ('month', '=', first)], limit=1)
            values = {'bottles': bottles, 'assigned_by_id': employee.id}
            if existing:
                existing.write(values)
            else:
                Merch.create(dict(values, employee_id=person.id, partner_id=partner_id, month=first))
        total = sum(Merch.search([('employee_id', '=', person.id), ('month', '=', first)]).mapped('bottles'))
        Field = request.env['ff.field.target'].sudo()
        monthly = Field.search([('employee_id', '=', person.id), ('month', '=', first), ('period', '=', 'month'),
                                ('week', '=', 0)], limit=1)
        if monthly:
            monthly.write({'bottle_target': total, 'assigned_by_id': employee.id})
        else:
            Field.create({'employee_id': person.id, 'month': first, 'period': 'month', 'week': 0,
                          'bottle_target': total, 'outlet_target': 0, 'assigned_by_id': employee.id})
        if 'ff.notification' in request.env:
            request.env['ff.notification'].sudo().ff_push(
                request.env._('New target'),
                request.env._('%(b)s bottles over %(n)s outlets (%(when)s).', b=total, n=len(rows),
                              when=first.strftime('%B %Y')), kind='info', employee=person)
        return ok({'assigned': len(rows), 'bottles': total})
