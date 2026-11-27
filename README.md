# openbench_task_layout

SciNote add-on (Rails engine) that shows a task's **Notes** and **Protocol** side by side on wide screens
(≥ 1280 px). Details stays full width above them; Notes stays in view while the protocol scrolls.
Narrower screens keep SciNote's stacked layout.

Implementation: two `deface` overrides on `my_modules/protocols` (a CSS class and a style partial).
No SciNote template, controller or Vue component is modified. Enable by adding to the Gemfile:

    gem 'openbench_task_layout', path: 'addons/openbench_task_layout'
