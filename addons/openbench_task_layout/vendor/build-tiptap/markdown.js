// SPDX-License-Identifier: MPL-2.0
// The browser's Markdown export / import / draft-recovery converter (the sync server never parses Markdown).
import { MarkdownManager } from '@tiptap/markdown';
import { Marked } from 'marked';
import Underline from '@tiptap/extension-underline';
import { schemaExtensions } from './schema.js';
import { MD_TOKEN } from './mention-node.js';

// ONE Markdown manager per page, on its OWN marked instance (a MarkdownManager registers its tokenizers with its marked instance; the
// default is the global one, which gained another copy on every export / import). Its `def` rule never takes a mention token for a link
// reference definition: `[#item~rep_item~7]: thawed` is a paragraph that starts with a chip, not a definition (it vanished on import).
const TOKEN_DEF = new RegExp(`^ {0,3}${MD_TOKEN.source.slice(1)}:`, 'i');   // i: marked matches reference labels case-insensitively
const tokenGuards = {
  def: (src) => (TOKEN_DEF.test(src) ? undefined : false)     // undefined: no definition here; false: marked's own rule
};
// Underline's own Markdown start() hint lowercases and searches the rest of the paragraph at every inline step (quadratic on a paragraph
// full of chips); marked's text rule already stops before every '<', so the hint is not needed (same as the mention tokenizer).
const MdUnderline = Underline.extend({ markdownTokenizer: { ...Underline.config.markdownTokenizer, start: () => -1 } });
const markdownExtensions = () => schemaExtensions().flatMap((e) => (e.name === 'starterKit' ? [e.configure({ underline: false }), MdUnderline] : [e]));
let mdManager = null;
export const markdown = () => {
  if (!mdManager) {
    const marked = new Marked();
    marked.use({ tokenizer: tokenGuards });
    mdManager = new MarkdownManager({ marked, extensions: markdownExtensions() });
  }
  return mdManager;
};
