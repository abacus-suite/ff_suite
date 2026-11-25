{
    'name': 'Field Force - App Reports',
    'version': '19.0.1.1.0',
    'category': 'Human Resources/Field Force',
    'summary': 'Reports in the Field Force app: own and team, by date range, with Excel and PDF export',
    'author': 'Field Force Suite',
    'depends': ['ff_mobile_api'],
    'data': [
        'security/ir.model.access.csv',
        'views/ff_client_visit_report_views.xml',
    ],
    'installable': True,
    'auto_install': True,
    'license': 'LGPL-3',
}
