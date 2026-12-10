(() => {
    const all = (selector, root = document) => Array.from(root.querySelectorAll(selector));
    const text = (node) => (node?.innerText || node?.textContent || "").trim();
    const label = (node) => node?.getAttribute("aria-label")?.trim() || "";
    const threadID = (path) => /^\/direct\/t\/([\w-]+)\/?$/.exec(path)?.[1] || null;
    const threadList = () => document.querySelector('[data-pagelet="IGDInboxThreadListScrollableAreaPagelet"]');
    const visible = (node) => !!node?.getClientRects().length && !node.closest('[aria-hidden="true"]');

    const dismissInboxNotificationPrompt = () => {
        if (location.origin !== 'https://www.instagram.com' || !/^\/direct\/inbox\/?$/.test(location.pathname)
            || !threadList()?.closest('[aria-hidden="true"]')) return;

        for (const dialog of all('[role="dialog"], [role="alertdialog"], dialog').filter(visible)) {
            const heading = dialog.querySelector('h1, h2, h3, [role="heading"]');
            if (!/^(?:Turn on Notifications|알림 설정)$/i.test(text(heading) || label(dialog))) continue;
            const later = all('button, [role="button"]', dialog).find(node => visible(node)
                && /^(?:Not Now|나중에 하기)$/i.test(label(node) || text(node)));
            later?.click();
            return;
        }
    };

    const composer = () => all('[contenteditable="true"][role="textbox"], main [contenteditable="true"]')
        .find(node => visible(node) && !threadList()?.contains(node));
    const exactUnread = (node) => node.getAttribute('data-unread') === 'true'
        || all('[aria-label]', node).some(item => /^(Unread|읽지 않음)$/i.test(label(item)));
    const allowedURL = (value, hosts) => {
        if (!value) return null;
        try {
            const url = new URL(value, location.origin);
            const trusted = hosts.some(host => url.hostname === host || url.hostname.endsWith('.' + host));
            return url.protocol === 'https:' && !url.username && !url.password && trusted ? url.href : null;
        } catch { return null; }
    };
    const mediaURL = (value) => allowedURL(value, ['instagram.com', 'cdninstagram.com', 'fbcdn.net', 'cdn.fbsbx.com']);
    const instagramURL = (value) => allowedURL(value, ['instagram.com']);
    const imageURL = (img) => mediaURL(img?.currentSrc || img?.src || img?.getAttribute('src'));
    const stickerImageURL = (image) => allowedURL(image.currentSrc || image.src,
        ['instagram.com', 'cdninstagram.com', 'fbcdn.net', 'cdn.fbsbx.com', 'giphy.com', 'tenor.com']);
    const profileLabel = (value) => value?.match(/^(.+?)님의 프로필 사진$/)?.[1]
        || value?.match(/^(.+?)['’]s profile (?:picture|photo)$/i)?.[1]
        || value?.match(/^profile (?:picture|photo) of (.+)$/i)?.[1] || null;
    const handleFor = (link) => {
        const href = instagramURL(link?.href);
        const handle = href && /^\/([\w.]+)\/?$/.exec(new URL(href).pathname)?.[1];
        return handle && !/^(direct|accounts|explore|reels|reel|stories|p|about|legal)$/i.test(handle) ? handle : null;
    };
    const avatarLabel = (image) => profileLabel(image?.alt) || profileLabel(label(image))
        || profileLabel(label(image?.closest('a[href]')));
    const avatarIn = (scope) => scope?.querySelector('img[aria-hidden="true"], img');
    const rowIdentity = (node, name) => {
        const avatars = all('img', node).map(img => {
            try { return new URL(img.currentSrc || img.src).pathname; }
            catch { return ""; }
        }).filter(Boolean).sort();
        return 'row:' + JSON.stringify([name, avatars]);
    };

    const conversationRows = () => {
        const found = new Map();
        for (const link of all('a[href*="/direct/t/"]', threadList() || document)) {
            const id = threadID(link.pathname);
            const name = label(link) || text(link.querySelector('[data-thread-title], h2, h3')) || text(link).split('\n')[0];
            if (!id || !name || !visible(link) || found.has(id)) continue;
            found.set(id, {
                node: link, id, threadID: id, name,
                preview: text(link.querySelector('[data-preview]')) || text(link).split('\n').slice(1, 3).join(' · '),
                unread: exactUnread(link), avatarURL: imageURL(avatarIn(link))
            });
        }

        const list = threadList();
        if (!list) return [...found.values()];
        const buttons = all('[role="button"][tabindex], button', list).filter(node =>
            !node.closest('a[href*="/direct/t/"]') && node.querySelector('img[aria-hidden="true"]')
            && visible(node) && !node.querySelector('[role="button"], button')
        );
        const rowsByKey = new Map();
        for (const node of buttons) {
            const leaves = all('span', node).filter(span => !span.children.length && visible(span) && text(span));
            const [title, excerpt] = leaves;
            if (!title) continue;
            const name = text(title);
            const id = rowIdentity(node, name);
            const bold = (element) => element && Number(getComputedStyle(element).fontWeight) >= 600;
            const row = { node, id, threadID: null, name, preview: text(excerpt),
                unread: exactUnread(node) || !!(bold(title) && bold(excerpt)), avatarURL: imageURL(avatarIn(node)) };
            const matches = rowsByKey.get(id) || [];
            matches.push(row);
            rowsByKey.set(id, matches);
        }

        // A duplicated row handle is never used to click a different conversation.
        const registryKey = Symbol.for('InstagramDM.conversationNodes');
        const registry = window[registryKey] ??= { tokens: new WeakMap(), next: 0, prefix: crypto.randomUUID() };
        for (const matches of rowsByKey.values()) {
            for (const row of matches) {
                if (matches.length > 1) {
                    if (!registry.tokens.has(row.node)) registry.tokens.set(row.node, ++registry.next);
                    row.id += ':' + registry.prefix + ':' + registry.tokens.get(row.node);
                }
                found.set(row.id, row);
            }
        }
        return [...found.values()];
    };

    const inboxScroller = (rows) => {
        const list = threadList();
        const boundary = list?.closest('[role="navigation"]') || list;
        let node = rows[0]?.node || list;
        while (node && boundary?.contains(node)) {
            if (node.clientHeight > 0 && /^(auto|scroll|overlay)$/.test(getComputedStyle(node).overflowY)) return node;
            node = node.parentElement;
        }
        return null;
    };

    const scrollInbox = (position, advance) => {
        const area = inboxScroller(conversationRows());
        if (!area) return false;
        const before = area.scrollTop;
        const next = Math.max(0, position) + (advance ? Math.max(48, area.clientHeight * 0.72) : 0);
        area.scrollTo({ top: next, behavior: 'instant' });
        return Math.abs(area.scrollTop - before) >= 1;
    };

    const transcriptSwitchKey = Symbol.for('InstagramDM.transcriptSwitch');
    const transcriptRoot = () => messageList() || document.querySelector('[role="log"], [data-message-list]');

    const activateConversation = (id) => {
        const row = conversationRows().find(item => item.id === id);
        if (!row || !row.node.isConnected) return false;
        const originalThread = threadID(location.pathname);
        const list = transcriptRoot();
        window[transcriptSwitchKey] = originalThread && list ? {
            thread: originalThread,
            oldNodes: new Map(all(messageNodes, list).map(node => [node, node.textContent]))
        } : null;
        row.node.click();
        return true;
    };

    const namedReceipt = /^(?:Seen by\s+|읽은 사람\s*[:：]?\s*)(.+)$/i;
    const singularReceipt = /^(.+?)(?:님이|이|가)\s+읽음$/;
    const genericReceipt = /^(?:Seen|읽음)$/i;
    const receiptLabels = '[data-read-by], [aria-label], [title], img[alt]';
    const readReceipt = (node) => {
        const value = label(node) || node.title || node.getAttribute('alt') || '';
        const readers = node.getAttribute('data-read-by')
            || value.match(namedReceipt)?.[1] || value.match(singularReceipt)?.[1];
        if (readers) return { seen: true, readers: readers.split(/,\s*/).map(name => name.trim())
            .filter(name => name && !/^\d+\s*(?:people|명)|^(everyone|all|모두)$/i.test(name)) };
        return { seen: genericReceipt.test(value), readers: [] };
    };

    const inlineReceipt = (node) => node.hasAttribute('data-read-by')
        || (!!label(node) && label(node) !== text(node));

    const messageNodes = '[data-message-id], [data-item-id], [role="article"], [role="row"]';
    const messageList = () => document.querySelector('[data-pagelet="IGDMessagesList"]');
    const messageIdentityKey = '__instagramDMMessageIdentity';
    const messageItemID = (node) => node?.getAttribute('data-item-id') || node?.getAttribute('data-message-id');
    const messageLocator = (row, key, itemID) => {
        if (itemID) return itemID;
        const state = window[messageIdentityKey] ??= { rows: new WeakMap(), next: 0 };
        const previous = state.rows.get(row);
        if (previous?.key === key) return previous.id;
        const id = 'dom:' + (++state.next);
        state.rows.set(row, { key, id });
        return id;
    };

    const historyArea = (list = messageList()) => {
        if (!list) return null;
        return [list, ...list.children, ...Array.from(list.children).flatMap(node => Array.from(node.children))]
            .find(node => node.clientHeight > 0 && /^(auto|scroll|overlay)$/.test(getComputedStyle(node).overflowY)) || null;
    };

    const historyPosition = (area) => {
        if (!area) return {offset: 0, extent: 0};
        const extent = Math.max(0, area.scrollHeight - area.clientHeight);
        const reverse = getComputedStyle(area).flexDirection === 'column-reverse';
        const offset = Math.max(0, reverse ? -area.scrollTop : extent - area.scrollTop);
        return {offset, extent};
    };

    const scrollHistory = (position = null, step = 0.55) => {
        const area = historyArea();
        if (!area) return false;
        const before = historyPosition(area);
        const next = position ?? (before.offset + Math.sign(step) * Math.max(12, area.clientHeight * Math.abs(step)));
        const offset = Math.min(Math.max(next, 0), before.extent);
        const reverse = getComputedStyle(area).flexDirection === 'column-reverse';
        area.scrollTo({top: reverse ? -offset : before.extent - offset, behavior: 'instant'});
        return Math.abs(historyPosition(area).offset - before.offset) >= 1;
    };


    const participants = (header, heading) => {
        const peerLink = header && all('a[href]', header).find(link => handleFor(link) && avatarIn(link));
        const avatar = avatarIn(peerLink);
        const peer = peerLink ? {
            name: text(heading) || avatarLabel(avatar) || handleFor(peerLink),
            handle: handleFor(peerLink), avatarURL: imageURL(avatar)
        } : null;
        const ownLink = all('a[href]').find(link => {
            if (threadList()?.contains(link) || messageList()?.contains(link) || header?.contains(link)) return false;
            return !!(handleFor(link) && avatarIn(link) && (profileLabel(label(link)) || avatarLabel(avatarIn(link))));
        });
        const own = ownLink ? {
            name: profileLabel(label(ownLink)) || avatarLabel(avatarIn(ownLink)) || handleFor(ownLink), avatarURL: imageURL(avatarIn(ownLink))
        } : null;
        return { own, peer };
    };

    const groupParticipant = (row) => {
        const group = row.closest('[role="group"][tabindex]');
        if (!group) return null;
        const candidate = group.parentElement;
        const scope = candidate && all('[role="group"][tabindex]', candidate).length === 1 ? candidate : group;
        const outsideMessage = (element) => !element.closest(messageNodes);
        const nameNode = all('[data-sender-name]', scope).find(outsideMessage);
        const avatar = all('img', scope).find(image => outsideMessage(image)
            && (image.hasAttribute('data-sender-avatar') || avatarLabel(image)
                || handleFor(image.closest('a[href]'))));
        const handle = handleFor(avatar?.closest('a[href]'));
        const name = text(nameNode) || avatarLabel(avatar) || handle;
        return name || avatar ? { name, handle, avatarURL: imageURL(avatar) } : null;
    };

    const attachmentsIn = (content) => {
        const attachments = [];
        const seen = new Set();
        const add = (kind, thumbnailURL, sourceURL, title = null, control = null) => {
            const key = [kind, thumbnailURL, sourceURL, title].join('|');
            if (seen.has(key) || attachments.length >= 8) return;
            seen.add(key);
            attachments.push({ id: String(attachments.length), kind, thumbnailURL, sourceURL, title, control });
        };
        const share = all('a[href]', content).map(link => instagramURL(link.href)).find(href =>
            href && /^\/(?:p|reels?|stories)\//.test(new URL(href).pathname));
        const media = all('video,audio', content);
        for (const asset of media) {
            const kind = asset.tagName.toLowerCase();
            const source = mediaURL(asset.currentSrc || asset.src || asset.querySelector('source')?.src);
            const poster = mediaURL(asset.poster);
            add(kind, poster, source, null);
        }
        const isSticker = (image) => {
            if (image.closest('[data-sticker], [data-sticker-id], [data-attachment-type="sticker"]')
                || /^(?:스티커|움짤|sticker|animated sticker|gif(?: sticker)?)$/i.test(image.alt || label(image) || label(image.closest('[role="button"]')))) {
                return true;
            }
            const width = Number(image.getAttribute('width'));
            const height = Number(image.getAttribute('height'));
            const asset = stickerImageURL(image);
            // Instagram's sticker-only rows also use an unlabelled, non-interactive square WebP.
            return !text(content) && !image.closest('button,[role="button"],a[href]')
                && width > 0 && width <= 180 && width === height
                && asset && /\.(webp|gif|png)$/i.test(new URL(asset).pathname);
        };
        const images = all('img', content).filter(image => {
            if (avatarLabel(image) || handleFor(image.closest('a[href]'))) return false;
            const width = Number(image.getAttribute('width'));
            const height = Number(image.getAttribute('height'));
            if (isSticker(image)) return !!stickerImageURL(image);
            return !!imageURL(image) && !(width > 0 && height > 0 && width <= 48 && height <= 48);
        });
        const isStory = share && /^\/stories\//.test(new URL(share).pathname)
            || content.matches('[data-attachment-type="story"], [aria-label="스토리"], [aria-label="Story"]')
            || !!content.querySelector('[data-attachment-type="story"], [aria-label="스토리"], [aria-label="Story"]')
            || all('svg[aria-label], svg title', content).some(node => /^(?:스토리|story)$/i.test(label(node) || text(node)));
        const reel = all('svg[aria-label], svg title', content)
            .find(node => /^(?:클립|릴스|clip|reels?)$/i.test(label(node) || text(node)));
        const reelControl = reel?.closest('[role="button"],button');
        if (isStory) {
            add('story', imageURL(images.at(-1)), share);
        } else if (reel || (share && /^\/reels?\//.test(new URL(share).pathname))) {
            add('reel', imageURL(images.at(-1)), share, null, reelControl);
        } else if (share) {
            add('share', imageURL(images.at(-1)), share);
        } else {
            for (const image of images) {
                const sticker = isSticker(image);
                const url = sticker ? stickerImageURL(image) : imageURL(image);
                if (!url) continue;
                if (attachments.some(attachment => attachment.thumbnailURL === url)) continue;
                if (sticker) {
                    add('sticker', url, url);
                    continue;
                }
                const control = image.closest('[role="button"],button');
                const overlay = control && all('img', control).some(item => {
                    const width = Number(item.getAttribute('width'));
                    const height = Number(item.getAttribute('height'));
                    return item !== image && width > 0 && height > 0 && width <= 48 && height <= 48;
                });
                if (control && overlay && !text(control)) add('video', url, null, null, control);
                else add('image', url, url);
            }
        }
        for (const link of all('a[download], a[data-attachment-name]', content)) {
            const source = mediaURL(link.href);
            if (source) add('file', null, source,
                link.getAttribute('data-attachment-name') || link.getAttribute('download') || text(link) || null);
        }
        return attachments;
    };

    const reactionBar = '[data-message-reactions], [data-reactions], [data-reaction-emoji]';
    const reactionLabel = /(?:react(?:ion|ed|s)?\b|반응|공감)/i;
    const reactionAction = /^(?:react(?: to (?:this |the )?message)?|add (?:a )?reaction|emoji reaction|(?:이모지로 )?반응(?: 추가|하기| 남기기)?|공감(?:하기)?)$/i;
    const replyAction = /^(?:reply(?: to (?:this |the )?message)?|답장(?:하기| 보내기)?)$/i;
    const quoteMarkup = '[data-replied-to], [data-reply-quote]';
    const sendingLabel = '[aria-label="Sending" i], [aria-label="전송 중"]';
    const sendingStatus = '[data-send-state="sending"], ' + sendingLabel;
    const emojiPattern = /(?:\p{Regional_Indicator}{2}|[0-9#*]\uFE0F?\u20E3|\p{Extended_Pictographic}(?:\uFE0F|\p{Emoji_Modifier})?(?:\u200D\p{Extended_Pictographic}(?:\uFE0F|\p{Emoji_Modifier})?)*)/gu;
    const emojiKey = (emoji) => emoji.replaceAll('\uFE0F', '');
    const emojiIn = (node) => {
        const value = node.getAttribute('data-reaction-emoji') || node.getAttribute('data-emoji')
            || [label(node), node.title, text(node), ...all('img[alt], svg[aria-label]', node)
                .map(item => item.getAttribute('alt') || label(item))].filter(Boolean).join(' ');
        return [...new Set(Array.from(value.matchAll(emojiPattern), match => emojiKey(match[0])))];
    };
    const controls = 'button, [role="button"], [role="menuitem"], [role="option"]';
    const actionControls = controls + ', [tabindex="0"]';
    const pickerControls = actionControls + ', [role="menuitemradio"], [role="menuitemcheckbox"], [role="gridcell"], [data-emoji]';
    const controlLabel = (node) => label(node) || node.title || text(node.querySelector('svg title')) || label(node.querySelector('svg, img')) || text(node);
    const messageActionLabel = (node) => controlLabel(node)
        .replace(/^.{1,100}?님의 메시지에(?: 대한)?\s+/, '')
        .replace(/^(reply|react) to .{1,100}?[’']s message$/i, '$1');
    const actionVisible = (node) => visible(node) && node.checkVisibility({ opacityProperty: true, visibilityProperty: true });
    const isReactionSummary = (node) => node.matches(reactionBar)
        || (reactionLabel.test(controlLabel(node)) && emojiIn(node).length > 0);
    const emojiBadge = (node) => emojiIn(node).length > 0
        && /^[\p{Extended_Pictographic}\p{Regional_Indicator}\p{Emoji_Modifier}\p{Number}\p{Mark}\u200D\s]*$/u.test(text(node));

    const messageReactions = (row, content) => {
        const parent = row.parentElement;
        const scope = parent && all(messageNodes, parent).filter(node => !node.closest('[aria-hidden="true"]')
            && !row.contains(node)).length === 0 ? parent : row;
        const summaries = all(controls + ', ' + reactionBar, scope).filter(node =>
            isReactionSummary(node) || (!content.contains(node) && emojiBadge(node)));
        for (let message = row, depth = 0; message.parentElement && depth < 4; message = message.parentElement, depth++) {
            const badge = message.nextElementSibling;
            if (badge && visible(badge) && !badge.matches(messageNodes) && !badge.querySelector(messageNodes) && emojiBadge(badge)) {
                summaries.push(badge);
            }
            if (message.parentElement.matches('[role="group"]')) break;
        }
        const found = new Map();
        for (const node of summaries) {
            if (summaries.some(child => child !== node && node.contains(child))) continue;
            const emojis = emojiIn(node);
            const count = Number(node.getAttribute('data-count') || /(?:^\D*(\d+)\s*(?:reactions?|반응|명)|(?:reactions?|반응)\s*(\d+)|(\d+)\s*$)/i
                .exec(controlLabel(node))?.slice(1).find(Boolean) || 0);
            const own = node.getAttribute('data-own') === 'true' || node.getAttribute('aria-pressed') === 'true'
                || /(?:remove (?:your )?reaction|(?:내|나의) (?:반응|공감)|(?:반응|공감) (?:취소|삭제)|회원님이 .*(?:공감|반응))/i.test(controlLabel(node));
            for (const emoji of emojis) {
                const display = emoji === '❤' ? '❤️' : emoji;
                const previous = found.get(display);
                found.set(display, {
                    emoji: display, count: emojis.length === 1 && count > 0 ? count : previous?.count ?? null,
                    own: own && emojis.length === 1 || previous?.own === true
                });
            }
        }
        return [...found.values()];
    };

    const messageText = (content) => {
        const clone = content.cloneNode(true);
        all('[data-igd-message-actions-hidden], time, script, style, ' + reactionBar + ', ' + quoteMarkup + ', ' + sendingLabel, clone)
            .forEach(node => node.remove());
        all(controls, clone).filter(node => isReactionSummary(node) || reactionAction.test(messageActionLabel(node))
            || replyAction.test(messageActionLabel(node))).forEach(node => node.remove());
        all(receiptLabels, clone).filter(node => inlineReceipt(node) && readReceipt(node).seen)
            .forEach(node => node.remove());
        all('br', clone).forEach(node => node.replaceWith(document.createTextNode('\n')));
        return text(clone);
    };

    const messageQuote = (row) => {
        const container = row.querySelector(quoteMarkup);
        if (container) {
            const excerpt = text(container.querySelector('[data-quote-text], [data-reply-text]')) || text(container);
            const author = container.getAttribute('data-quote-author') || text(container.querySelector('[data-quote-author]'));
            if (excerpt && author) return { author, excerpt };
        }
        let message = row;
        for (let depth = 0; message.parentElement && depth < 5; depth++, message = message.parentElement) {
            const quoted = message.previousElementSibling;
            const caption = quoted?.previousElementSibling;
            if (!quoted || !caption || quoted.matches(messageNodes) || quoted.querySelector(messageNodes)) continue;
            const captionText = text(caption);
            const author = captionText.match(/^.{1,100}?(?:이|가)\s+(.{1,80}?)에게 보낸 답장$/)?.[1]
                || captionText.match(/^(?:You|.{1,100}?) replied to (.{1,80}?)$/i)?.[1];
            const excerpt = text(quoted);
            if (author && (excerpt || quoted.querySelector('img, video, audio'))) {
                return { author: /^(?:회원님|you)$/i.test(author) ? null : author, excerpt: excerpt || null };
            }
            if (message.parentElement.matches('[role="group"]')) break;
        }
        return null;
    };

    const isAfterMessage = (node, bottom, nextTop) => {
        const rect = node.getBoundingClientRect();
        return rect.top >= bottom - 2 && rect.top <= bottom + 40 && rect.bottom <= nextTop + 2;
    };

    const standaloneReceipts = (node) => {
        if (!visible(node) || node.matches(messageNodes) || node.querySelector(messageNodes)
            || node.closest('[data-igd-message-actions-hidden], ' + quoteMarkup)) return [];
        const receipts = [node, ...all(receiptLabels, node)]
            .filter(item => visible(item) && !item.closest('[data-igd-message-actions-hidden], ' + quoteMarkup))
            .map(readReceipt).filter(receipt => receipt.seen);
        if (!receipts.length && genericReceipt.test(text(node))) return [{ seen: true, readers: [] }];
        return receipts;
    };

    const receiptsForMessage = (row, content, list, bottom, nextTop, inspectFooter) => {
        const receipts = [row, ...all(receiptLabels, row)].filter(node =>
            visible(node) && !node.closest('[data-igd-message-actions-hidden], ' + quoteMarkup)
            && (node.hasAttribute('data-read-by') || (node !== row && (!content.contains(node) || inlineReceipt(node))))
        ).map(readReceipt).filter(receipt => receipt.seen);
        for (let owner = row, depth = 0; owner.parentElement && owner !== list && depth < 5; depth++, owner = owner.parentElement) {
            if (all(messageNodes, owner).some(node => !row.contains(node) && !node.contains(row))) break;
            for (const sibling of [owner.nextElementSibling, owner.previousElementSibling]) {
                if (sibling && isAfterMessage(sibling, bottom, nextTop)) receipts.push(...standaloneReceipts(sibling));
            }
        }
        if (inspectFooter && !receipts.length) {
            const footer = [...(list.querySelector(':scope > div > div')?.children || [])];
            receipts.push(...footer.filter(node => isAfterMessage(node, bottom, nextTop)).flatMap(standaloneReceipts));
        }
        return receipts;
    };

    const relayIdentifier = (value) => {
        if (typeof value === 'number' && Number.isSafeInteger(value) && value > 0) return String(value);
        return typeof value === 'string' && /^[\w$.-]+$/.test(value) ? value : null;
    };
    const relayMilliseconds = (value) => {
        if (typeof value !== 'number' && (typeof value !== 'string' || !/^\d+$/.test(value))) return null;
        const result = Number(value);
        return Number.isSafeInteger(result) && result > 0 ? result : null;
    };
    const receiptContext = (route) => {
        if (!route || typeof window.require !== 'function') return null;
        try {
            const module = window.require('WmiRelayEnvironmentProvider');
            const provider = module?.default || module;
            const account = window.require('CurrentUser');
            const source = provider?.getInstance()?.getRelayEnvironment()?.getStore()?.getSource();
            const viewerID = relayIdentifier((account?.default || account)?.getEIMU());
            return source && viewerID ? { route, source, viewerID, thread: null, names: new Map() } : null;
        } catch {
            return null;
        }
    };
    const receiptMessage = (row, content, context, outgoing) => {
        if (!context) return null;
        const fiberFor = node => {
            const name = Object.keys(node).find(key => key.startsWith('__reactFiber$'));
            return name ? node[name] : null;
        };
        let fiber = fiberFor(row) || fiberFor(content);
        // The site's row component links both Relay fragments to the rendered message.
        for (let level = 0; fiber && level < 24; level++, fiber = fiber.return) {
            const props = fiber.memoizedProps;
            const ref = props?.currentMessageRef || props?.slideMessageRef;
            const threadRef = props?.viewerThreadRef;
            if (typeof ref?.__id !== 'string' || typeof threadRef?.__id !== 'string') continue;
            const message = context.source.get(ref.__id);
            const thread = context.source.get(threadRef.__id);
            const messageFBID = relayIdentifier(message?.thread_fbid);
            const threadFBID = relayIdentifier(thread?.thread_fbid);
            const fbid = messageFBID || threadFBID;
            const key = relayIdentifier(thread?.thread_key);
            const sender = relayIdentifier(message?.sender_fbid);
            const timestamp = relayMilliseconds(message?.timestamp_ms);
            if (!thread || !fbid || (threadFBID && threadFBID !== fbid)
                || (key !== context.route && fbid !== context.route)
                || !sender || (sender === context.viewerID) !== outgoing || timestamp === null) return null;
            if (context.thread && context.thread.fbid !== fbid) return null;
            context.thread ??= { fbid, record: thread };
            return { timestamp, sender };
        }
        return null;
    };
    const receiptSnapshot = (context) => {
        if (!context?.thread) return null;
        for (const id of context.thread.record.users?.__refs ?? []) {
            const user = context.source.get(id);
            const reader = relayIdentifier(user?.interop_messaging_user_fbid);
            const name = user?.full_name || user?.username;
            if (reader && reader !== context.viewerID && typeof name === 'string' && name.trim()) {
                if (!context.names.has(reader)) context.names.set(reader, name.trim());
            }
        }
        const marks = new Map();
        for (const id of context.thread.record.slide_read_receipts?.__refs ?? []) {
            const record = context.source.get(id);
            const reader = relayIdentifier(record?.participant_fbid);
            const mark = relayMilliseconds(record?.watermark_timestamp_ms);
            if (reader && reader !== context.viewerID && mark !== null) {
                marks.set(reader, Math.max(marks.get(reader) ?? 0, mark));
            }
        }
        return {
            threadFBID: context.thread.fbid, viewerID: context.viewerID,
            names: Object.fromEntries(context.names), watermarks: Object.fromEntries(marks)
        };
    };

    const parseMessages = (list, hasDedicatedList, people, historyOffset = 0, includeControls = false, receiptsContext = null) => {
        const rows = all(messageNodes, list).filter(row =>
            !threadList()?.contains(row) && !row.closest('[aria-hidden="true"]')
            && (hasDedicatedList || row.hasAttribute('data-message-id') || row.hasAttribute('data-item-id')
                || !!row.closest('[role="grid"]')));
        const candidates = new Set(rows);
        const outerRows = rows.filter(row => {
            for (let parent = row.parentElement; parent && parent !== list; parent = parent.parentElement) {
                if (candidates.has(parent)) return false;
            }
            return true;
        }).map(row => ({ row, rect: row.getBoundingClientRect() }))
            .filter(({ rect }) => rect.width > 0 && rect.height > 0)
            .sort((a, b) => a.rect.top - b.rect.top);
        // Instagram virtualizes the transcript. If a variant retains a long transcript, keep
        // a bounded window centered near the browser's current scroll position.
        const area = historyArea(list);
        const viewport = area?.getBoundingClientRect();
        const firstVisible = historyOffset > 0 && viewport ? outerRows.findIndex(({ rect }) =>
            rect.height > 0 && rect.bottom >= viewport.top && rect.top <= viewport.bottom) : -1;
        const start = firstVisible >= 0 ? Math.max(0, firstVisible - 40) : Math.max(0, outerRows.length - 150);
        return outerRows.slice(start, start + 150).flatMap(({ row, rect }, index) => {
            const labelIDs = (row.getAttribute('aria-labelledby') || '').trim().split(/\s+/).filter(Boolean);
            const labelledContent = labelIDs.map(id => document.getElementById(id)).find(node => node && row.contains(node));
            const content = row.querySelector('[data-message-text]') || labelledContent
                || row.querySelector('[role="gridcell"]') || row;
            const body = messageText(content);
            const attachments = attachmentsIn(content);
            if (!body && !attachments.length) return [];
            const nestedIDs = new Set(all('[data-item-id], [data-message-id]', row).map(messageItemID));
            const itemID = messageItemID(row) || (nestedIDs.size === 1 && [...nestedIDs][0]) || null;
            const explicitDirection = row.getAttribute('data-outgoing');
            const alignedRight = row.matches('[role="article"]')
                && getComputedStyle(row.parentElement).flexDirection === 'row-reverse';
            const outgoing = explicitDirection === null ? alignedRight : explicitDirection === 'true';
            const person = outgoing ? people.own : groupParticipant(row) || people.peer;
            const senderID = row.getAttribute('data-sender-id');
            const sender = row.getAttribute('data-sender');
            const receiptRecord = receiptMessage(row, content, receiptsContext, outgoing);
            const author = sender || person?.name || null;
            if (receiptRecord && !outgoing && author) receiptsContext.names.set(receiptRecord.sender, author);
            const senderKey = senderID ? 'id:' + senderID
                : !sender && person?.handle ? 'handle:' + person.handle.toLowerCase() : null;
            const next = outerRows[start + index + 1];
            const inspectFooter = hasDedicatedList && historyOffset <= 1 && !next;
            const receipts = outgoing ? receiptsForMessage(row, content, list, rect.bottom,
                next?.rect.top ?? Infinity, inspectFooter) : [];
            const key = JSON.stringify([labelledContent?.id, body, outgoing,
                attachments.map(attachment => [attachment.kind,
                    assetPath(attachment.thumbnailURL || attachment.sourceURL)])]);
            return [{
                id: messageLocator(row, key, itemID),
                itemID, body,
                attachments: includeControls ? attachments : attachments.map(({control, ...attachment}) => ({
                    ...attachment, requiresResolution: !!control && !attachment.sourceURL
                })),
                readers: [...new Set(receipts.flatMap(receipt => receipt.readers))],
                seen: receipts.some(receipt => receipt.seen),
                author,
                senderKey,
                avatarURL: mediaURL(row.getAttribute('data-sender-avatar')) || person?.avatarURL || null,
                outgoing, historyOffset, receiptTimestampMs: receiptRecord?.timestamp ?? null,
                parsedReactions: messageReactions(row, content), quote: messageQuote(row),
                delivery: outgoing && (row.matches(sendingStatus) || all(sendingStatus, row).some(visible)) ? 'sending' : null,
                ...(includeControls ? { row, content } : {})
            }];
        });

    };

    const assetPath = (url) => url ? new URL(url).pathname : null;

    const findMessage = (reference) => {
        const list = messageList();
        if (!list || !threadID(location.pathname)) return null;
        const messages = parseMessages(list, true, {}, historyPosition(historyArea(list)).offset, true);
        const exact = messages.find(message => message.id === reference.id
            || (reference.itemID && message.itemID === reference.itemID));
        if (exact) return exact;
        const candidates = messages.filter((message, index) =>
            message.body === reference.body && message.outgoing === reference.outgoing
            && JSON.stringify(message.attachments.map(item => assetPath(item.thumbnailURL || item.sourceURL)))
                === JSON.stringify(reference.assets)
            && ((reference.previous && messages[index - 1]?.id === reference.previous)
                || (reference.next && messages[index + 1]?.id === reference.next)));
        return candidates.length === 1 ? candidates[0] : null;
    };

    const pointerPoint = (node, viewport = { top: 0, right: innerWidth, bottom: innerHeight, left: 0 }) => {
        const target = node.getBoundingClientRect();
        const left = Math.max(0, viewport.left, target.left);
        const right = Math.min(innerWidth, viewport.right, target.right);
        const top = Math.max(0, viewport.top, target.top);
        const bottom = Math.min(innerHeight, viewport.bottom, target.bottom);
        if (right <= left || bottom <= top) return null;
        const x = (left + right) / 2;
        const y = (top + bottom) / 2;
        return node.contains(document.elementFromPoint(x, y)) ? { x, y } : null;
    };

    const revealMessage = (reference) => {
        const message = findMessage(reference);
        if (!message) return null;
        const area = historyArea();
        const initial = area?.getBoundingClientRect();
        const rect = message.row.getBoundingClientRect();
        const nearTop = initial && rect.top < initial.top + Math.min(280, initial.height / 2);
        message.row.scrollIntoView({ block: nearTop ? 'center' : 'nearest', behavior: 'instant' });
        const viewport = area?.getBoundingClientRect();
        return pointerPoint(message.content, viewport) || pointerPoint(message.row, viewport);
    };

    const innermostControls = (nodes) => nodes.filter(node =>
        !nodes.some(child => child !== node && node.contains(child)));

    const messageAction = (reference, pattern) => {
        const message = findMessage(reference);
        if (!message) return null;
        let scope = message.row;
        for (let depth = 0; scope && depth < 4; depth++, scope = scope.parentElement) {
            if (all(messageNodes, scope).some(node => node !== message.row && !message.row.contains(node)
                && !node.contains(message.row))) return null;
            const matching = innermostControls(all(actionControls, scope)
                .filter(node => actionVisible(node) && pattern.test(messageActionLabel(node))));
            const available = matching.map(node => ({ node, point: pointerPoint(node) })).filter(option => option.point);
            if (available.length === 1) return { message, ...available[0] };
            if (available.length > 1) return null;
        }
        return null;
    };

    const openReactions = (reference) => {
        const action = messageAction(reference, reactionAction);
        if (!action) return null;
        window.__instagramDMReactionMenu = {
            row: action.message.row, itemID: action.message.itemID,
            existing: new Set(all(pickerControls).filter(actionVisible))
        };
        return action.point;
    };

    const ownsReactionMenu = (message, opened) => message && opened
        && (opened.row === message.row || (opened.itemID && opened.itemID === message.itemID));
    const newReactionControl = (node, opened, row) => actionVisible(node) && !opened.existing.has(node)
        && (!messageList()?.contains(node) || row.parentElement?.contains(node))
        && !threadList()?.contains(node) && !node.closest('nav, [role="navigation"], [data-pagelet="IGDComposerForCannes"]')
        && !node.closest('[data-message-reactions], [data-reactions]');
    const reactionNames = {
        '❤': /heart|love|하트|사랑/i, '😂': /tears of joy|laugh|웃음|기쁨/i,
        '😮': /wow|surpris|open mouth|놀람|놀란/i, '😢': /sad|crying|슬픔|우는/i,
        '😡': /angry|rage|화난|분노/i, '👍': /thumbs? up|like|좋아요|엄지/i
    };
    const chooseReaction = (reference, emoji) => {
        const message = findMessage(reference);
        const opened = window.__instagramDMReactionMenu;
        if (!ownsReactionMenu(message, opened)) return null;
        const normalized = emojiKey(emoji);
        const candidates = innermostControls(all(pickerControls).filter(node => {
            if (!newReactionControl(node, opened, message.row)) return false;
            const emojis = emojiIn(node);
            return emojis.length === 1 ? emojis[0] === normalized
                : !emojis.length && reactionNames[normalized]?.test(controlLabel(node));
        })).map(node => pointerPoint(node)).filter(Boolean);
        if (candidates.length !== 1) return null;
        window.__instagramDMReactionMenu = null;
        return candidates[0];
    };

    const expandReactions = (reference) => {
        const message = findMessage(reference);
        const opened = window.__instagramDMReactionMenu;
        if (!ownsReactionMenu(message, opened)) return null;
        const buttons = innermostControls(all(actionControls).filter(node => {
            return newReactionControl(node, opened, message.row)
                && /^(?:more(?: reactions| emojis)?|(?:add|choose|pick|select) (?:an? )?emoji|customi[sz]e(?: reactions)?|(?:이모지|이모티콘|반응) (?:더 보기|선택)|더 많은 (?:반응|이모지|이모티콘)|더 보기|추가|plus|\+)$/i
                    .test(controlLabel(node));
        })).map(node => pointerPoint(node)).filter(Boolean);
        if (buttons.length !== 1) return null;
        opened.existing = new Set(all(pickerControls).filter(actionVisible));
        return buttons[0];
    };

    const searchReactions = (reference, query) => {
        const message = findMessage(reference);
        const opened = window.__instagramDMReactionMenu;
        if (!ownsReactionMenu(message, opened)) return false;
        const field = all('input[type="search"]').find(node => newReactionControl(node, opened, message.row)
            && /^(?:search emojis?|이모티콘 검색|이모지 검색)$/i.test(label(node) || node.placeholder));
        if (!field) return false;
        Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(field, query);
        field.dispatchEvent(new Event('input', { bubbles: true }));
        return true;
    };

    const reactionsFor = (reference) => findMessage(reference)?.parsedReactions ?? null;

    const moreMessageActions = /^(?:(?:more|message)(?: menu| options| actions)?|options|(?:메시지 )?(?:더 보기|더보기|옵션(?: 더 보기)?|추가 옵션))$/i;
    const optionSurfaces = '[role="menu"], [role="dialog"], [role="alertdialog"], dialog, [data-message-options]';
    const optionControls = actionControls + ', [role="menuitemradio"], [role="menuitemcheckbox"], [role="radio"], '
        + '[role="checkbox"], input[type="checkbox"], input[type="radio"], label[for]';
    const optionFields = 'input:not([type]), input[type="text"], input[type="search"], textarea, [contenteditable="true"]';
    const messageOptionAnchor = /^(?:copy\b|reply\b|react\b|forward\b|edit\b|unsend\b|delete\b|remove\b|report\b|pin\b|unpin\b|save\b|답장|반응|복사|전달|수정|전송 취소|보내기 취소|삭제|신고|고정|저장)/i;
    const destructiveOption = /^(?:unsend\b|delete\b|remove\b|report\b|(?:메시지 )?(?:전송 취소|보내기 취소|삭제|신고))/i;
    const editOption = /^(?:edit(?: message)?|(?:메시지 )?수정(?:하기)?)$/i;
    const saveEditOption = /^(?:save(?: changes)?|done|edit(?: message)?|(?:수정 |변경사항 )?저장|수정(?: 완료)?|완료)$/i;
    const editingComposer = /^(?:edit message|메시지 수정)$/i;
    const sendEditOption = /^(?:send|보내기|전송)$/i;
    const closeOption = /^(?:cancel(?: edit)?|close|(?:수정 )?취소|닫기)$/i;
    const explicitOptionLabel = (node) => label(node) || text(document.getElementById(node.getAttribute('aria-labelledby')))
        || text(node.labels?.[0]);
    const optionLabel = (node) => (explicitOptionLabel(node) || controlLabel(node)).replace(/\s+/g, ' ').trim();
    const optionAvailable = (node) => actionVisible(node) && !node.closest('[inert], [aria-disabled="true"]')
        && !node.disabled && !node.control?.disabled;
    const initialOptions = () => new Set(all(optionSurfaces + ', ' + optionControls + ', ' + optionFields).filter(actionVisible));
    const inOptionRegion = (node, state) => {
        const list = messageList();
        const row = node.closest(messageNodes);
        return !node.contains(state.row) && (!list?.contains(node) || state.row.parentElement?.contains(node))
            && (!row || row === state.row || state.row.contains(row) || row.contains(state.row))
            && !threadList()?.contains(node) && !node.closest('[data-message-reactions], [data-reactions]');
    };

    const openMessageOptions = (reference, useContextEvent = false) => {
        const action = useContextEvent ? null : messageAction(reference, moreMessageActions);
        const message = action?.message ?? (useContextEvent ? findMessage(reference) : null);
        const point = action?.point ?? (message && pointerPoint(message.content, historyArea()?.getBoundingClientRect()));
        if (!message || !point) return null;
        window.__instagramDMMessageOptions = {
            path: location.pathname, row: message.row, originalBody: message.body, initial: initialOptions(),
            linkedMenu: action?.node.getAttribute('aria-controls'), ids: new WeakMap(), selection: new Map(), fields: new Map()
        };
        return point;
    };

    const optionsState = () => {
        const state = window.__instagramDMMessageOptions;
        return state?.path === location.pathname ? state : null;
    };

    const inlineEditor = (state) => {
        if (!state.editing) return null;
        const list = messageList();
        const activeComposer = composer();
        const fields = [activeComposer, ...all(optionFields, state.row)].filter(node => node && optionAvailable(node));
        for (const field of fields) {
            const usesComposer = field === activeComposer;
            if (usesComposer && (!editingComposer.test(optionLabel(field))
                || (field !== state.editField && messageText(field) !== state.originalBody))) continue;
            for (let scope = field.parentElement, depth = 0; scope && depth < 8; scope = scope.parentElement, depth++) {
                if (scope === document.body || scope.contains(list) || scope === list) break;
                const buttons = all(optionControls, scope).filter(node => actionVisible(node)
                    && (usesComposer || !state.initial.has(node)));
                const save = buttons.find(node => saveEditOption.test(optionLabel(node))
                    || (usesComposer && sendEditOption.test(optionLabel(node))));
                const cancel = buttons.find(node => closeOption.test(optionLabel(node)));
                if (save && cancel) {
                    state.editField = field;
                    return { scope, field, save, cancel };
                }
            }
        }
        return null;
    };

    const contextualSurface = (state) => {
        state.editor = inlineEditor(state);
        const candidates = all(optionSurfaces).filter(node => actionVisible(node) && inOptionRegion(node, state)
            && (!state.initial.has(node) || all(optionControls + ', ' + optionFields, node)
                .some(child => actionVisible(child) && !state.initial.has(child))));
        const dialogs = candidates.filter(node => node.matches('[role="dialog"], [role="alertdialog"], dialog'));
        const matching = innermostControls(dialogs.length ? dialogs : candidates);
        if (matching.length === 1) return matching[0];
        if (matching.length > 1) return null;
        if (state.editor) {
            state.inlineSurface = state.editor.scope;
            return state.editor.scope;
        }
        const linked = state.linkedMenu && document.getElementById(state.linkedMenu);
        if (linked && actionVisible(linked) && inOptionRegion(linked, state)
            && all(optionControls, linked).some(node => !state.initial.has(node) && optionAvailable(node))) return linked;

        // Some versions attach a role-less menu as a sibling of the message.
        if (state.surface && state.surface !== state.inlineSurface && actionVisible(state.surface) && inOptionRegion(state.surface, state)
            && all(optionControls + ', ' + optionFields, state.surface).some(node => actionVisible(node))) return state.surface;
        const fresh = innermostControls(all(optionControls).filter(node => !state.initial.has(node)
            && optionAvailable(node) && inOptionRegion(node, state) && optionLabel(node)));
        const anchor = fresh.find(node => messageOptionAnchor.test(optionLabel(node)));
        if (!anchor) return null;
        for (let scope = anchor.parentElement, depth = 0; scope && depth < 5; scope = scope.parentElement, depth++) {
            const scoped = fresh.filter(node => scope.contains(node));
            if (!inOptionRegion(scope, state)) break;
            if (scoped.length >= 2 && scoped.some(node => node !== anchor && messageOptionAnchor.test(optionLabel(node)))
                && !all(optionControls, scope).some(node => actionVisible(node) && state.initial.has(node))) return scope;
        }
        return null;
    };

    const optionID = (state, node, label) => {
        const previous = state.ids.get(node);
        if (previous?.label === label) return previous.id;
        const id = crypto.randomUUID();
        state.ids.set(node, { id, label });
        return id;
    };

    const messageOptions = () => {
        const state = optionsState();
        const surface = state && contextualSurface(state);
        if (!surface) return null;
        state.surface = surface;
        state.selection.clear();
        state.fields.clear();
        const editor = state.editor?.scope === surface ? state.editor : null;
        const controls = editor ? [editor.save, editor.cancel] : all(optionControls, surface);
        const options = innermostControls(controls.filter(node => optionAvailable(node)
            && !node.matches(optionFields) && !optionAvailable(node.control) && optionLabel(node))).map(node => {
            const label = optionLabel(node);
            const savesEdit = editor?.save === node && sendEditOption.test(label);
            const id = optionID(state, node, label);
            const selected = node.checked || node.control?.checked
                || node.getAttribute('aria-checked') === 'true' || node.getAttribute('aria-pressed') === 'true';
            state.selection.set(id, node);
            return { id, label: selected ? '✓ ' + label : label, destructive: destructiveOption.test(label), savesEdit };
        });
        const inputs = editor ? [editor.field] : all(optionFields, surface);
        const fields = inputs.filter(node => optionAvailable(node) && !node.readOnly).map(node => {
            const label = explicitOptionLabel(node) || node.placeholder || node.getAttribute('aria-placeholder') || null;
            const id = optionID(state, node, label);
            state.fields.set(id, node);
            return { id, label, value: (node.value ?? node.innerText) || '',
                multiline: node.matches('textarea, [aria-multiline="true"]'), isSearch: node.type === 'search' };
        });
        const heading = label(surface) || text(document.getElementById(surface.getAttribute('aria-labelledby')))
            || text(surface.querySelector('h1, h2, h3, [role="heading"]')) || null;
        return options.length || fields.length || heading || editor
            ? { title: heading, options, fields, editingMessage: Boolean(editor) } : null;
    };

    const messageOptionControl = (id, close = false) => {
        const state = optionsState();
        const surface = state && contextualSurface(state);
        if (!surface || surface !== state.surface) return null;
        const node = close ? all(optionControls, surface).find(item => optionAvailable(item)
            && closeOption.test(optionLabel(item))) : state.selection.get(id);
        if (!node || !surface.contains(node) || !optionAvailable(node)) return null;
        node.scrollIntoView({ block: 'nearest', behavior: 'instant' });
        const point = pointerPoint(node);
        if (point && !close && !state.editor && editOption.test(optionLabel(node))) state.editing = true;
        return point;
    };

    const focusMessageOptionField = (id) => {
        const state = optionsState();
        const surface = state && contextualSurface(state);
        const field = surface && surface === state.surface && state.fields.get(id);
        if (!field || !surface.contains(field) || !optionAvailable(field) || field.readOnly) return false;
        field.focus();
        if (document.activeElement !== field) return false;
        if (field.select) field.select();
        else {
            const range = document.createRange();
            range.selectNodeContents(field);
            getSelection().removeAllRanges();
            getSelection().addRange(range);
        }
        return true;
    };

    const hasMessageOptions = () => {
        const state = optionsState();
        return !!(state && contextualSurface(state));
    };
    const clearMessageOptions = () => { window.__instagramDMMessageOptions = null; };

    const replyIndicator = '[data-reply-to], [data-reply-preview], [data-replying-to]';
    const replyLabel = /^(?:replying to\b|답장 대상|.+(?:에게|에 대한) 답장(?: 중)?)/i;
    const cancelReplyLabel = /^(?:cancel reply|remove reply|close reply|답장 (?:취소|닫기|삭제))$/i;
    const replyContext = () => {
        const field = composer();
        const list = messageList();
        for (let scope = field?.parentElement; scope && scope !== document.body; scope = scope.parentElement) {
            if (list && scope.contains(list)) break;
            const indicator = all(replyIndicator + ', [aria-label], [role="status"], span', scope)
                .find(node => !field.contains(node) && visible(node)
                    && (node.matches(replyIndicator) || replyLabel.test(label(node) || text(node))));
            const cancel = all(controls, scope).find(node => visible(node)
                && (cancelReplyLabel.test(controlLabel(node)) || (indicator && /^(?:close|remove|닫기)$/i.test(controlLabel(node)))));
            if (indicator || cancel) return { indicator, cancel };
        }
        return null;
    };
    const beginReply = (reference) => {
        const field = composer();
        if (!field || text(field) || replyContext()) return null;
        return messageAction(reference, replyAction)?.point ?? null;
    };
    const composerReady = (reply, focus = false) => {
        const field = composer();
        if (!field || editingComposer.test(optionLabel(field)) || !!replyContext() !== reply) return false;
        if (focus) {
            if (text(field)) return false;
            field.focus();
        }
        return document.activeElement === field;
    };
    const cancelReply = (draft) => {
        const field = composer();
        const context = replyContext();
        if (!field || !context) return false;
        if (draft && text(field) === draft.trim()) {
            field.focus();
            const selection = getSelection();
            const range = document.createRange();
            range.selectNodeContents(field);
            selection.removeAllRanges();
            selection.addRange(range);
            document.execCommand('delete');
        }
        context.cancel?.click();
        return !!context.cancel;
    };

    const composerMain = () => composer()?.closest('[role="main"], main') || null;
    const composerMediaInput = (kind) => {
        const field = composer();
        const main = composerMain();
        if (!field || !main || text(field)) return null;
        for (let scope = field.parentElement; scope && main.contains(scope); scope = scope.parentElement) {
            const inputs = all('input[type="file"]', scope).filter(item => {
                const accept = item.accept.toLowerCase();
                return !item.disabled && (accept.includes(kind + '/')
                    || (kind === 'image' ? /\.(?:png|jpe?g|webp|gif|heic)\b/ : /\.(?:mp4|mov|m4v|webm)\b/).test(accept));
            });
            if (inputs.length === 1) return inputs[0];
            if (inputs.length > 1) return null;
        }
        return null;
    };

    const openMediaInput = () => {
        const main = composerMain();
        if (!main || text(composer())) return false;
        const buttons = all(controls, main).filter(node => visible(node) && !messageList()?.contains(node)
            && /^(?:(?:add|attach|upload|choose) (?:media|(?:a )?(?:photo|image|video)s?(?: (?:or|and) videos?)?)|(?:사진|이미지|동영상|사진 또는 동영상)(?: 추가| 첨부| 선택| 보내기)?)$/i
                .test(controlLabel(node)));
        if (buttons.length !== 1) return false;
        buttons[0].click();
        return true;
    };

    const mediaPreview = () => all('[data-media-preview], [data-attachment-preview], [role="dialog"], img[src^="blob:"], video[src^="blob:"]')
        .filter(node => visible(node) && (node.matches('[data-media-preview], [data-attachment-preview]')
            || (node.matches('img,video') && composerMain()?.contains(node))
            || !!node.querySelector('[data-media-preview], [data-attachment-preview], img[src^="blob:"], video[src^="blob:"]')));

    const mediaSendState = (previousTail, kind, submit = false) => {
        const field = composer();
        const list = messageList();
        if (!field || text(field)) return null;
        const last = list && parseMessages(list, true, {}, historyPosition(historyArea(list)).offset)
            .findLast(item => item.outgoing);
        if (previousTail !== undefined && last && previousTail !== last.id
            && last.attachments.some(attachment => attachment.kind === kind)) return { state: 'sent' };
        if (previousTail === undefined) return { tail: last?.id ?? null };
        const previews = mediaPreview();
        for (const preview of previews) {
            for (let node = preview; node && node !== document.body; node = node.parentElement) {
                if (list && node.contains(list) && node !== composerMain()) break;
                const send = all(controls, node).filter(item => visible(item)
                    && !item.disabled && item.getAttribute('aria-disabled') !== 'true'
                    && /^(?:send(?: message| photo| video)?|전송|보내기|(?:사진|동영상) 보내기)$/i.test(controlLabel(item)));
                if (send.length === 1) {
                    if (submit) send[0].click();
                    return { state: 'ready' };
                }
                if (node === composerMain()) break;
            }
        }
        return { state: 'waiting' };
    };

    const stickerLabel = /(?:sticker|giphy|gif|스티커|움짤)/i;
    const stickerPicker = () => all('[data-sticker-picker], [role="dialog"], [role="menu"]')
        .find(node => visible(node) && (node.hasAttribute('data-sticker-picker') || stickerLabel.test(label(node))
            || all('input', node).some(input => stickerLabel.test(label(input) + ' ' + input.placeholder))));
    const openStickers = () => {
        const main = composerMain();
        if (!main) return false;
        if (stickerPicker()) return true;
        const buttons = all(controls, main).filter(node => visible(node) && stickerLabel.test(controlLabel(node))
            && !node.closest(messageNodes) && !messageList()?.contains(node));
        const trigger = buttons.find(node => /sticker|스티커/i.test(controlLabel(node))) || buttons[0];
        if (!trigger) return false;
        trigger.click();
        return true;
    };
    const stickerChoices = () => {
        const picker = stickerPicker();
        if (!picker) return null;
        const choices = new Map();
        for (const image of all('img', picker)) {
            const control = image.closest(controls);
            const thumbnailURL = stickerImageURL(image);
            if (!control || !picker.contains(control) || !visible(control) || !thumbnailURL) continue;
            const title = image.alt || controlLabel(control) || null;
            const id = control.getAttribute('data-sticker-id') || thumbnailURL;
            if (!choices.has(id)) choices.set(id, { id, title, thumbnailURL, control });
            if (choices.size >= 40) break;
        }
        return [...choices.values()];
    };
    const stickerOptions = () => stickerChoices()?.map(({control, ...option}) => option) ?? null;
    const searchStickers = (value) => {
        const picker = stickerPicker();
        const field = picker && all('input:not([type="hidden"])', picker)
            .find(input => visible(input) && (input.type === 'search' || /(?:search|검색)/i.test(label(input) + ' ' + input.placeholder)));
        if (!field) return false;
        Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(field, value);
        field.dispatchEvent(new Event('input', { bubbles: true }));
        return true;
    };
    const chooseSticker = (id) => {
        const sticker = stickerChoices()?.find(item => item.id === id);
        return sticker?.control.isConnected ? pointerPoint(sticker.control) : null;
    };

    const activateAttachment = (messageID, attachmentID, attachmentPath) => {
        const list = messageList();
        if (!list || !threadID(location.pathname)) return false;
        const messages = parseMessages(list, true, {}, historyPosition(historyArea(list)).offset, true);
        const matchesAsset = (item) => item.control && (!attachmentPath || assetPath(item.thumbnailURL) === attachmentPath);
        let attachment = messages.find(item => item.id === messageID)?.attachments
            .find(item => item.id === attachmentID && matchesAsset(item));
        if (!attachment && attachmentPath) {
            const candidates = messages.flatMap(item => item.attachments.filter(matchesAsset));
            if (candidates.length === 1) attachment = candidates[0];
        }
        const control = attachment?.control;
        if (!control?.isConnected) return false;
        control.click();
        return true;
    };

    const remoteTyping = (list) => {
        if (!list) return false;
        const pattern = /^(?:(?:.+?\s+(?:is|are)\s+)?typing|(?:.+?\s+)?(?:메시지를\s+)?(?:입력|작성)\s*중)[.…\s]*$/i;
        return all('[data-typing-indicator], [aria-live], [role="status"], [aria-label]', list)
            .some(node => !node.closest(messageNodes) && visible(node)
                && (node.hasAttribute('data-typing-indicator') || pattern.test(label(node) || text(node))));
    };

    const snapshot = () => {
        dismissInboxNotificationPrompt();
        const thread = threadID(location.pathname);
        const field = composer();
        const chat = field?.closest('[role="main"], main') || document.querySelector('[role="main"], main');
        const liveHeader = document.querySelector('[data-pagelet="IGDInboxHeaderOffMsys"]');
        const heading = chat?.querySelector('[data-thread-title], header h1, header h2, header [role="heading"]')
            || liveHeader?.querySelector('[title], [dir="auto"]');
        const entries = conversationRows();
        const area = inboxScroller(entries);
        const areaTop = area?.getBoundingClientRect().top ?? 0;
        const scrollTop = area?.scrollTop ?? 0;
        const conversations = entries.map(({ node, ...row }) => ({
            ...row,
            scrollPosition: area ? Math.max(0, scrollTop + node.getBoundingClientRect().top - areaTop - area.clientHeight * 0.35) : null
        }));
        const dedicatedList = messageList() || chat?.querySelector('[role="log"], [data-message-list]');
        const list = dedicatedList || chat;
        const people = thread ? participants(liveHeader, heading) : {};
        const history = historyPosition(historyArea(dedicatedList));
        const pendingSwitch = window[transcriptSwitchKey];
        const oldTranscriptVisible = !!(thread && list && pendingSwitch && thread !== pendingSwitch.thread
            && all(messageNodes, list).some(node => pendingSwitch.oldNodes.get(node) === node.textContent));
        const receiptsContext = receiptContext(thread);
        const messages = thread && list && !oldTranscriptVisible
            ? parseMessages(list, !!dedicatedList, people, history.offset, false, receiptsContext) : [];
        const transcriptLoading = list?.getAttribute('aria-busy') === 'true'
            || !!list?.querySelector('[role="progressbar"], [aria-busy="true"]');
        const threadReady = !oldTranscriptVisible && !!thread && (messages.length > 0
            || (!transcriptLoading && (!!dedicatedList || (!!field && !!heading))));
        if (pendingSwitch && thread !== pendingSwitch.thread && threadReady) window[transcriptSwitchKey] = null;
        return {
            loginRequired: /^\/(?:accounts\/(?:login|two_factor|onetap)|challenge|checkpoint)(?:\/|$)/.test(location.pathname)
                || !!document.querySelector('input[type="password"]'),
            isDirect: location.pathname.startsWith('/direct/'),
            threadReady,
            remoteTyping: threadReady && remoteTyping(dedicatedList),
            inboxReady: visible(threadList()) || conversations.length > 0 || !!field || !!dedicatedList,
            thread, title: text(heading), threadAvatarURL: imageURL(avatarIn(liveHeader)), canSend: !!field, conversations, messages,
            webReceipts: receiptSnapshot(receiptsContext),
            historyOffset: history.offset, historyExtent: history.extent,
            inboxScrollTop: scrollTop,
            inboxCanAdvance: !!area && Math.ceil(scrollTop + area.clientHeight) < area.scrollHeight
        };
    };
    const notificationInbox = () => {
        dismissInboxNotificationPrompt();
        if (location.origin !== 'https://www.instagram.com' || location.pathname !== '/direct/inbox/'
            || !visible(threadList())) return null;
        const entries = conversationRows().map(({node, ...row}) => row);
        return { conversations: entries };
    };

    return {
        snapshot, composer, activateConversation, activateAttachment, scrollInbox, scrollHistory, notificationInbox,
        revealMessage, openReactions, chooseReaction, expandReactions, searchReactions, reactionsFor,
        openMessageOptions, messageOptions, messageOptionControl, focusMessageOptionField, hasMessageOptions, clearMessageOptions,
        beginReply, composerReady, cancelReply, composerMediaInput, openMediaInput, mediaSendState,
        openStickers, stickerOptions, searchStickers, chooseSticker,
        stickersVisible: () => !!stickerPicker()
    };
})()
