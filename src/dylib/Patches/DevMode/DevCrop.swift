/// Capture-only proposals. Work on the two hit paths and their nearest
/// siblings, never scan every element on each pointer movement.
enum DevCrop {
    static let script = #"""
    function suggestCrop(first,last,k,ox,oy,width,height){
      const sx=first[0]*k+ox,sy=first[1]*k+oy,ex=last[0]*k+ox,ey=last[1]*k+oy;
      const left=Math.min(sx,ex),top=Math.min(sy,ey),right=Math.max(sx,ex),bottom=Math.max(sy,ey);
      const w=right-left,h=bottom-top;
      function hit(x,y){
        let el=document.elementFromPoint(x,y);
        for(let i=0;el?.shadowRoot && i<8;i++){
          const inner=el.shadowRoot.elementFromPoint(x,y);
          if(!inner || inner===el) break;
          el=inner;
        }
        return el;
      }
      const parent=n=>n?.parentElement || n?.getRootNode().host;
      const box=n=>n.getBoundingClientRect();
      const visible=r=>r.width>=6*k && r.height>=6*k &&
          r.left>=ox && r.top>=oy && r.right<=ox+width*k && r.bottom<=oy+height*k;
      function proposal(r,el){
        return {bounds:[(r.left-ox)/k,(r.top-oy)/k,(r.right-ox)/k,(r.bottom-oy)/k],mask:el?radii(el):[]};
      }
      const path=node=>{
        const result=[];
        for(let n=node;n && n!==document.body && n!==document.documentElement && result.length<16;n=parent(n))
          result.push(n);
        return result;
      };
      const a=path(hit(sx,sy)), b=path(hit(ex,ey));
      const common=a.find(n=>b.includes(n));
      const firstItem=common?a[a.indexOf(common)-1]:a.at(-1);
      const lastItem=common?b[b.indexOf(common)-1]:b.at(-1);
      // Distinct sibling cards count even if the drag began on a heading
      // and ended inside an illustration. A hairline crossing a gutter does not.
      if(firstItem && lastItem && firstItem!==lastItem && parent(firstItem)===parent(lastItem)){
        const l=box(firstItem),r=box(lastItem);
        const gapX=Math.max(l.left-r.right,r.left-l.right);
        const gapY=Math.max(l.top-r.bottom,r.top-l.bottom);
        const axis=gapX>=gapY?'width':'height';
        const similar=Math.max(l.width/r.width,r.width/l.width,l.height/r.height,r.height/l.height)<3.6;
        const reach=axis==='width'?w:h;
        // A small stroke across two layout rows should not pull an entire
        // page section into the crop. Allow shallow sweeps between repeated
        // cards, but require cross-axis coverage for dissimilar siblings.
        const cross=axis==='width'?'height':'width';
        const breadth=axis==='width'?h:w;
        const peers=firstItem.localName===lastItem.localName &&
                    Math.max(l[cross],r[cross])<=1.4*Math.min(l[cross],r[cross]);
        const span=Math.max(l[cross],r[cross]);
        const intentional=breadth>=0.24*span || (peers && reach>=0.42*Math.max(l[axis],r[axis]));
        if(visible(l) && visible(r) && intentional && similar && Math.max(gapX,gapY)>=-1 &&
           reach>=Math.max(gapX,gapY)+Math.min(l[axis],r[axis])*0.24){
          const siblings=parent(firstItem)?.children;
          const list=siblings && siblings.length<=128 ? Array.from(siblings) : [firstItem,lastItem];
          const targets=[l,r];
          for(const n of list){
            if(n===firstItem || n===lastItem) continue;
            const t=box(n);
            if(!visible(t) || t.width>Math.max(l.width,r.width)*1.8 || t.height>Math.max(l.height,r.height)*1.8) continue;
            if(t.left+t.width/2>=left && t.left+t.width/2<=right && t.top+t.height/2>=top && t.top+t.height/2<=bottom)
              targets.push(t);
          }
          return proposal({left:Math.min(...targets.map(t=>t.left)),top:Math.min(...targets.map(t=>t.top)),
                           right:Math.max(...targets.map(t=>t.right)),bottom:Math.max(...targets.map(t=>t.bottom))});
        }
      }
      // For a loose marquee, include the nearby siblings whose centres are
      // deliberately enclosed. Reject giant ancestors and ambiguous slivers.
      if(w<10*k || h<10*k) return null;
      const mid=path(hit((left+right)/2,(top+bottom)/2));
      let best=null,score=0.64;
      for(const n of new Set([...a,...b,...mid])){
        const r=box(n);
        if(!visible(r)) continue;
        const overlap=Math.max(0,Math.min(right,r.right)-Math.max(left,r.left))*
                      Math.max(0,Math.min(bottom,r.bottom)-Math.max(top,r.top));
        const fit=overlap/(w*h+r.width*r.height-overlap);
        if(fit>score && Math.max(Math.abs(r.left-left),Math.abs(r.top-top),
           Math.abs(r.right-right),Math.abs(r.bottom-bottom))<=Math.max(12*k,Math.min(w,h)*0.29)){
          score=fit;best=proposal(r,n);
        }
      }
      if(score>0.9) return best;
      for(const n of mid.slice(0,6)){
        if(n.children.length<2 || n.children.length>96) continue;
        const items=[];
        for(const child of n.children){
          const r=box(child);
          if(!visible(r) || r.width*r.height>w*h*1.4) continue;
          if(r.left+r.width/2>=left && r.left+r.width/2<=right &&
             r.top+r.height/2>=top && r.top+r.height/2<=bottom) items.push(r);
        }
        if(items.length<2) continue;
        const union={left:Math.min(...items.map(t=>t.left)),top:Math.min(...items.map(t=>t.top)),
                     right:Math.max(...items.map(t=>t.right)),bottom:Math.max(...items.map(t=>t.bottom))};
        if(Math.abs(union.left-left)+Math.abs(union.right-right)<w*0.38 &&
           Math.abs(union.top-top)+Math.abs(union.bottom-bottom)<h*0.38) return proposal(union);
      }
      return best;
    }
    """#
}
