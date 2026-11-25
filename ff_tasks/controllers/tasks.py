"""Tasks in the app: my list, moving one along, and giving one to my team."""
from odoo import http
from odoo.http import request

from odoo.addons.ff_base.tools import to_iso
from odoo.addons.ff_mobile_api.controllers.clients import to_int, visible_client
from odoo.addons.ff_mobile_api.controllers.common import ApiError, api_route, body, ok, ref


def in_territory(person, partner):
    """Whether the client is in the territory of the person (mapped to them, or in one of their territories)."""
    if not (person and partner):
        return None
    person, partner = person.sudo(), partner.sudo()
    if 'ff_employee_ids' in partner._fields and person in partner.ff_employee_ids:
        return True
    if 'ff_district_ids' in person._fields and 'ff_district_ids' in partner._fields:
        mine = person.ff_district_ids | person.ff_secondary_district_ids
        return bool(mine and partner.ff_district_ids & mine)
    return None


def task_data(task):
    own = in_territory(task.employee_id, task.partner_id)
    return {
        'territory': None if own is None else ('own' if own else 'other'),
        'id': task.id,
        'name': task.name,
        'description': task.description or None,
        'employee': ref(task.employee_id),
        'customer': ref(task.partner_id),
        'due': task.date_deadline.isoformat() if task.date_deadline else None,
        'priority': task.priority or '0',
        'category': task.category or None,
        'category_label': dict(task._fields['category'].selection).get(task.category) if task.category else None,
        'state': task.state,
        'is_overdue': task.is_overdue,
        'requires_photo': task.requires_photo,
        'onsite_only': bool(task.onsite_only and task.partner_id),
        'onsite_m': task.onsite_radius,
        'assigned_by': task.assigned_by_employee_id.name or task.assigned_by_id.name or None,
        'started_at': to_iso(task.started_at),
        'done_at': to_iso(task.done_at),
        'done_note': task.done_note or None,
        'visit_type': task.visit_id.visit_type if (task.visit_id and task.visit_id.visit_type) else 'offsite',
        'visit_id': task.visit_id.id or None,
    }


def _task(employee, task_id, manage=False):
    task = request.env['ff.task'].sudo().browse(task_id).exists()
    allowed = task and (task.employee_id == employee or
                        (manage and task.employee_id in employee._ff_subordinates()))
    if not allowed:
        raise ApiError('Task not found.', 404, 'not_found')
    return task


class FieldForceTasksApi(http.Controller):

    @api_route('/api/v1/tasks', methods=('GET',))
    def tasks(self, employee, scope='mine', state=None, **kw):
        if scope == 'team' and not employee._ff_subordinates():
            raise ApiError('You have no team.', 403, 'forbidden')
        states = [s for s in (state or '').split(',') if s] or None
        tasks = request.env['ff.task'].ff_for_employee(employee, scope, states)
        due = kw.get('due') or kw.get('date')
        if due:
            tasks = tasks.filtered(lambda t: t.date_deadline and t.date_deadline.isoformat() == due)
        open_tasks = tasks.filtered(lambda t: t.state in ('todo', 'in_progress'))
        return ok({
            'summary': {
                'open': len(open_tasks),
                'overdue': len(open_tasks.filtered('is_overdue')),
                'done': len(tasks.filtered(lambda t: t.state == 'done')),
            },
            'tasks': [task_data(task) for task in tasks],
        })

    @api_route('/api/v1/tasks/<int:task_id>', methods=('GET',))
    def task(self, employee, task_id, **kw):
        return ok(task_data(_task(employee, task_id, manage=True)))

    @api_route('/api/v1/tasks/<int:task_id>/<string:action>', methods=('POST',))
    def move(self, employee, task_id, action, **kw):
        states = {'start': 'in_progress', 'done': 'done'}
        if action not in states:
            raise ApiError('Unknown action.', 404, 'not_found')
        task = _task(employee, task_id).ff_set_state(employee, states[action], body())
        return ok(task_data(task))

    @api_route('/api/v1/tasks', methods=('POST',))
    def create(self, employee, **kw):
        data = body()
        if data.get('partner_id'):
            data['partner_id'] = visible_client(employee, to_int(data['partner_id'])).id
        task = request.env['ff.task'].ff_create_from_app(employee, data)
        return ok(task_data(task), status=201)

    @api_route('/api/v1/tasks/territory-check', methods=('GET',), manager=True)
    def territory_check(self, employee, employee_id=None, partner_id=None, **kw):
        """Is this client in the territory of the person the task is for? ``in_territory`` is false for a client that
        belongs to another territory (the app then shows an "Other territory" tag)."""
        env = request.env
        person = env['hr.employee'].sudo().browse(to_int(employee_id)).exists()
        partner = env['res.partner'].sudo().browse(to_int(partner_id)).exists()
        if not person or not partner:
            raise ApiError('Choose the person and the client.', 400, 'invalid')
        mine = env['ff.district'] if 'ff.district' not in env else (
            (person.ff_district_ids | person.ff_secondary_district_ids)
            if 'ff_district_ids' in person._fields else env['ff.district'])
        partner_districts = partner.ff_district_ids if 'ff_district_ids' in partner._fields else env['ff.district']
        mapped = person in partner.ff_employee_ids if 'ff_employee_ids' in partner._fields else False
        inside = bool(mapped or (mine and partner_districts & mine))
        return ok({
            'in_territory': inside,
            'client_territory': partner_districts[:1].name or None,
            'employee_territories': mine.mapped('name')[:5],
        })

    @api_route('/api/v1/tasks/categories', methods=('GET',), manager=True)
    def categories(self, employee, **kw):
        """The task categories and which of them must be done at the customer (from the task type)."""
        Task = request.env['ff.task']
        rows = []
        for code, label in Task._fields['category'].selection:
            onsite, radius = Task.ff_onsite_rule(code)
            rows.append({'code': code, 'label': label, 'onsite_only': onsite, 'onsite_m': radius or None})
        return ok(rows)
