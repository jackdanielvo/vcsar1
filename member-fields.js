/* ============================================================
   VCSAR Team 1 — questions on the Members page (vcsar1.org/members)

   Each person on the team list signs in and answers these. Officers see
   everyone's answers in the Team report and can download them as a CSV.

   TO ADD A QUESTION: add one line to a section below (or a new section).
   No database change is needed; answers are saved as they are.

     key      short id: lowercase letters, numbers and _ only.
              Never rename a key once people have answered (their answers
              are stored under it). Changing the label is fine.
     label    the question as people see it.
     type     'select'   pick one of `options`
              'text'     short typed answer
              'textarea' longer note
     options  for 'select' only.
     hint     optional small print under the question.
     summary  true = count the answers in the Team report's summary
              (useful for ordering: "how many size L jackets?").
     column   false = leave out of the Team report table (still in the CSV).
   ============================================================ */
(function () {
  function range(from, to) {
    var out = [];
    for (var n = from; n <= to; n++) out.push(String(n));
    return out;
  }

  window.MEMBER_SECTIONS = [
    {
      title: 'Clothing sizes',
      fields: [
        { key: 'jacket',       label: 'Jacket size',    type: 'select',
          options: ['XS', 'S', 'M', 'L', 'XL', '2XL', '3XL', '4XL'], summary: true },
        { key: 'pants_waist',  label: 'Pants: waist',   type: 'select',
          options: range(26, 52), hint: 'The waist number on pants that fit you (inches).', summary: true },
        { key: 'pants_inseam', label: 'Pants: inseam',  type: 'select',
          options: range(26, 38), hint: 'The length number on pants that fit you (inches).', summary: true },
        { key: 'waist',        label: 'Waist size',     type: 'select',
          options: range(24, 60), hint: 'Measured around your waist, in inches (for belts and harnesses).', summary: true }
      ]
    },
    {
      title: 'Notes',
      fields: [
        { key: 'size_notes', label: 'Anything else about fit?', type: 'textarea', column: false,
          placeholder: "For example: women's cut, tall sizes, between sizes" }
      ]
    }
  ];
})();
