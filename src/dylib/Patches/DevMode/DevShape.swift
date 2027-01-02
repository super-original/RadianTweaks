import AppKit

/// Pairs of horizontal and vertical radii in CSS order, relative to the border box.
struct DevShape {
    static let script = #"""
    function radii(el) {
      if(!el) return [];
      const r=el.getBoundingClientRect();
      if(!r.width || !r.height) return [];
      // Resolve lengths in the untransformed local border box. Preserve the
      // rectangular fallback when a transform changes the order of corners.
      const length=(token,size)=>token?.endsWith('%')?parseFloat(token)*size/100:
                                  token?.endsWith('px')?parseFloat(token):NaN;
      const points=(list,even=false)=>{
        if(list.length<3 || list.length>512) return [];
        const v=list.flatMap(([x,y])=>[x,y]);
        return v.every(i=>Number.isFinite(i) && i>=-2 && i<=3)?[even?-3:-2,...v]:[];
      };
      // Sample only single, closed silhouettes. Multiple contours, open
      // strokes and filters are ambiguous, so preserve their complete pixels.
      const closed=d=>d.length<=16000 && (d.match(/[Mm]/g)||[]).length===1 && /[zZ]\s*$/.test(d);
      function contour(shape,map,even){
        try {
          const total=shape.getTotalLength();
          if(total>0 && total<100000){
            const count=Math.max(64,Math.min(512,Math.ceil(total/1.4)));
            return points(Array.from({length:count},(_,i)=>map(shape.getPointAtLength(total*i/count))),even);
          }
        } catch {}
        return [];
      }
      if(el instanceof SVGGeometryElement || el instanceof SVGSVGElement){
        const shape=el instanceof SVGGeometryElement?el:el.childElementCount===1?el.firstElementChild:null;
        if(shape instanceof SVGGeometryElement){
          const style=getComputedStyle(shape), matrix=shape.getScreenCTM();
          const d=shape.getAttribute('d')||'';
          if(matrix && style.fill!=='none' && style.stroke==='none' && style.filter==='none' &&
             style.clipPath==='none' && (!d || closed(d))){
            return contour(shape,p=>{
              const q=p.matrixTransform(matrix);
              return [(q.x-r.left)/r.width,(q.y-r.top)/r.height];
            },style.fillRule==='evenodd');
          }
        }
      }
      let mask=[];
      for(let n=el;n;n=n.parentElement || n.getRootNode().host){
        const s=getComputedStyle(n);
        if(s.rotate!=='none' || (s.scale!=='none' && s.scale.includes('-'))) return [];
        if(s.transform!=='none'){
          const m=new DOMMatrixReadOnly(s.transform);
          if(!m.is2D || m.b || m.c || m.a<=0 || m.d<=0) return [];
        }
        // A full-bleed image frequently gets its silhouette from its wrapper.
        // An ordinary rounded parent with visible overflow does not clip it.
        if(n!==el){
          if(s.clipPath==='none' && (s.overflowX==='visible' || s.overflowY==='visible')) continue;
          const b=n.getBoundingClientRect();
          if(Math.max(...['left','right','top','bottom'].map(i=>Math.abs(b[i]-r[i])))>0.25) continue;
        }
        const w=n.offsetWidth||r.width,h=n.offsetHeight||r.height;
        if(s.clipPath!=='none'){
          const path=/^path\((?:(evenodd|nonzero),\s*)?"([^"]+)"\)$/.exec(s.clipPath);
          if(path && closed(path[2])){
            const geometry=document.createElementNS('http://www.w3.org/2000/svg','path');
            geometry.setAttribute('d',path[2]);
            return contour(geometry,q=>[q.x/w,q.y/h],path[1]==='evenodd');
          }
          if(s.clipPath.startsWith('polygon(')){
            const tokens=s.clipPath.slice(8,-1).split(',').map(t=>t.trim());
            const even=tokens[0]==='evenodd';
            if(even || tokens[0]==='nonzero') tokens.shift();
            if(tokens.length>512) return [];
            return points(tokens.map(t=>{
              const [x,y]=t.split(/\s+/);
              return [length(x,w)/w,length(y,h)/h];
            }),even);
          }
          const match=/^(circle|ellipse)\(([^()]*)\)$/.exec(s.clipPath);
          if(!match) return [];
          const [sizes,pos='50% 50%']=match[2].split(/\bat\b/).map(t=>t.trim());
          const [x,y]=pos.split(/\s+/);
          const cx=length(x,w),cy=length(y,h);
          const radius=(t,size,c)=>!t||t==='closest-side'?Math.min(c,size-c):
                                  t==='farthest-side'?Math.max(c,size-c):length(t,size);
          const [a,b]=sizes.split(/\s+/);
          const circle=match[1]==='circle';
          const rx=circle && a && !a.endsWith('side')?length(a,Math.hypot(w,h)/Math.SQRT2):radius(a,w,cx);
          const ry=circle?(a && !a.endsWith('side')?rx:radius(a,h,cy)):radius(b,h,cy);
          const d=(a==='farthest-side'?Math.max:Math.min)(rx,ry);
          const oval=[cx/w,cy/h,(circle?d:rx)/w,(circle?d:ry)/h];
          if(!oval.every(Number.isFinite) || rx<=0 || ry<=0) return [];
          return oval;
        }
        if(mask.length) continue;
        const a=[s.borderTopLeftRadius,s.borderTopRightRadius,s.borderBottomRightRadius,s.borderBottomLeftRadius].flatMap(v=>{
          const [x,y=x]=v.split(' ');
          return [length(x,w)/w,length(y,h)/h];
        });
        if(!a.every(Number.isFinite) || !a.some(v=>v>0)) continue;
        const f=Math.max(1,a[0]+a[2],a[4]+a[6],a[1]+a[7],a[3]+a[5]);
        mask=a.map(x=>x/f);
      }
      return mask;
    }
    """#
    var values = [Double]()
    func png(_ image:CGImage, original:Data? = nil) -> Data? {
        guard let path = outline(CGFloat(image.width),CGFloat(image.height)) else {
            return original ?? NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])
        }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard let c = CGContext(data:nil,width:image.width,height:image.height,bitsPerComponent:8,bytesPerRow:0,
                                space:image.colorSpace?.model == .rgb ? image.colorSpace! : CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.addPath(path)
        c.clip()
        c.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        guard let result = c.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage:result).representation(using:.png,properties:[:])
    }

    func outline(_ w:CGFloat,_ h:CGFloat) -> CGPath? {
        if values.count >= 7, values.count <= 1025, values.count % 2 == 1,
           values[0] == -2 || values[0] == -3,
           values.dropFirst().allSatisfy({ (-2...3).contains($0) }) {
            let path = CGMutablePath()
            for i in stride(from:1,to:values.count,by:2) {
                let p = CGPoint(x:values[i]*w,y:(1-values[i+1])*h)
                if i == 1 { path.move(to:p) } else { path.addLine(to:p) }
            }
            path.closeSubpath()
            return path.intersection(CGPath(rect:CGRect(x:0,y:0,width:w,height:h), transform:nil),
                                     using:values[0] == -3 ? .evenOdd : .winding)
        }
        if values.count == 4, values.allSatisfy({ $0.isFinite && abs($0) < 100 }), values[2] > 0, values[3] > 0 {
            let rect = CGRect(x:(values[0]-values[2])*w, y:(1-values[1]-values[3])*h,
                              width:2*values[2]*w, height:2*values[3]*h)
            let oval = CGPath(ellipseIn:rect,transform:nil)
            let box = CGRect(x:0,y:0,width:w,height:h)
            return box.contains(rect) ? oval : oval.intersection(CGPath(rect:box, transform:nil))
        }
        guard values.count == 8, values.allSatisfy({ (0...1).contains($0) }), values.contains(where:{$0>0}) else { return nil }
        let path = CGMutablePath()
        // Quartz's origin is bottom left. Connect quarter ellipses by tangent lines.
        for i in 0..<4 {
            let rx = values[2*i]*w, ry = values[2*i+1]*h
            let x:CGFloat = i == 0 || i == 3 ? 0 : w
            let y:CGFloat = i < 2 ? h : 0
            if rx*ry == 0 {
                if i == 0 { path.move(to:.init(x:x,y:y)) } else { path.addLine(to:.init(x:x,y:y)) }
                continue
            }
            let t = CGAffineTransform(translationX:x == 0 ? rx : w-rx,y:y == 0 ? ry : h-ry).scaledBy(x:rx,y:ry)
            let angle = CGFloat(2-i) * .pi/2
            path.addArc(center:.zero,radius:1,startAngle:angle,endAngle:angle - .pi/2,clockwise:true,transform:t)
        }
        path.closeSubpath()
        return path
    }
}
